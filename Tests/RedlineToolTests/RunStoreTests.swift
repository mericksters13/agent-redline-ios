#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RunStoreTests {
    private let temporary = TemporaryFolder("RunStoreTests")
    private var store: RunStore { RunStore(HubPaths(root: temporary.url)) }
    private let profile = SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-26-4")

    private func device() -> ManagedSimulator {
        ManagedSimulator(id: UUID(), name: "Redline " + UUID().uuidString, profile: profile)
    }

    private func job(_ key: String) -> RunRequest {
        RunRequest(
            key: key,
            session: "session",
            agent: "Agent",
            task: "Check",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: profile
        )
    }

    private func running(_ key: String = "one") throws -> SimulatorRun {
        let run = try store.change { ledger in
            ledger.devices.append(device())
            let next = try ledger.claim(job(key), pressure: nil)
            let i = try ledger.index(next.id)
            ledger.runs[i].phase = .running
            return ledger.runs[i]
        }
        try store.prepare(run.id)
        return run
    }

    @Test func concurrentRequestsReserveOnlyOneBuild() async throws {
        let store = store
        try store.change { $0.devices = [device(), device()] }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<16 {
                let request = job(String(i))
                group.addTask { _ = try store.change { try $0.claim(request, pressure: nil) } }
            }
            try await group.waitForAll()
        }
        let state = try store.read()
        #expect(state.runs.count == 16)
        #expect(state.runs.filter { $0.phase == .building }.count == 1)
        #expect(state.runs.filter { $0.device == nil }.count == 15)
        let first = try #require(state.runs.first)
        let repeated = try store.change { try $0.claim(first.request, pressure: nil) }
        #expect(repeated.id == first.id)
        var changed = first.request
        changed.agent = "Another"
        #expect(throws: RunProblem.self) { try store.change { try $0.claim(changed, pressure: nil) } }
        #expect(throws: RunProblem.self) { try store.finish(first.id) }
        #expect(throws: RunProblem.self) { try store.cancel(first.id) }
    }

    @Test func queueRetriesAndCleanupKeepTheStatusTime() throws {
        let queuedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let request = job("waiting")
        let queued = try store.change { try $0.claim(request, pressure: "Busy", now: queuedAt) }
        #expect(queued.statusDate == queuedAt)
        let retried = try store.change { try $0.claim(request, pressure: "Disk full") }
        #expect(retried.statusDate == queuedAt)

        let cancelled = try store.cancel(queued.id)
        let cancelledAt = try #require(cancelled.statusDate)
        #expect(cancelledAt > queuedAt)
        #expect(try store.read().runs.first?.statusDate == cancelledAt)

        let run = try running("new")
        let released = try store.release(run.id, phase: .running) { _, _ in }
        let finishedAt = try #require(released.statusDate)
        #expect(released.phase == .finished)
        #expect(finishedAt >= cancelledAt)
        try store.removeBuild(run.id, trigger: .manual)
        let reopened = try #require(store.read().runs.last)
        #expect(reopened.removedBuild)
        #expect(reopened.statusDate == finishedAt)
    }

    @Test func statusTimeFollowsChangesAndSurvivesReload() throws {
        let previous = Date(timeIntervalSince1970: 1_700_000_000)
        var run = SimulatorRun(request: job("one"), phaseStartedAt: previous.timeIntervalSince1970)
        for phase in [
            SimulatorRun.Phase.building, .running, .resetting, .isolated, .queued, .cancelled, .finished, .failed,
        ] {
            run.phaseStartedAt = previous.timeIntervalSince1970
            run.phase = phase
            let changed = try #require(run.statusDate)
            #expect(changed > previous)
            run.phase = phase
            run.keepBuild.toggle()
            let data = try HubPaths.encoder.encode(run)
            let decoded = try HubPaths.decoder.decode(SimulatorRun.self, from: data)
            #expect(decoded.statusDate == changed)
        }
    }

    @Test func olderRunsOnlyShowTimesTheLedgerRecorded() throws {
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        for phase in [SimulatorRun.Phase.finished, .failed] {
            let old = SimulatorRun(request: job("old"), phase: phase, released: stamp)
            let data = try HubPaths.encoder.encode(old)
            #expect(!String(decoding: data, as: UTF8.self).contains("phaseStartedAt"))
            let run = try HubPaths.decoder.decode(SimulatorRun.self, from: data)
            #expect(run.statusDate == stamp)
        }
        let live = SimulatorRun(request: job("boot"), phase: .running, bootedAt: stamp.timeIntervalSince1970)
        #expect(live.statusDate == stamp)
        let unknown = SimulatorRun(request: job("old"), phase: .cancelled)
        #expect(unknown.statusDate == nil)
    }

    @Test func queuedRunCanBeCancelledWithoutRestarting() throws {
        let waiting = try store.change { try $0.claim(job("one"), pressure: nil) }
        #expect(waiting.phase == .queued)
        _ = try store.cancel(waiting.id)
        try store.change { $0.devices = [device()] }
        let retried = try store.change { try $0.claim(job("one"), pressure: nil) }
        #expect(retried.phase == .cancelled)
        #expect(retried.device == nil)
    }

    @Test func failuresIsolateThenPreferAMatchingSpare() throws {
        let first = try running()
        var attempts = 0
        let failed = try store.release(first.id, phase: .running) { _, _ in
            attempts += 1
            throw RunProblem("Reset failed.")
        }
        #expect(attempts == 2)
        #expect(failed.phase == .isolated)
        #expect(failed.released == nil)
        #expect(throws: RunProblem.self) { try store.removeBuild(first.id, trigger: .manual) }
        let waiting = try store.change { try $0.claim(job("two"), pressure: nil) }
        #expect(waiting.phase == .queued)
        let spare = device()
        try store.change { $0.devices.append(spare) }
        let started = try store.change { try $0.claim(job("two"), pressure: nil) }
        #expect(started.id == waiting.id)
        #expect(started.device == spare.id)
        let repaired = try store.release(first.id, phase: .isolated) { device, _ in
            #expect(device.first?.id == first.device)
        }
        #expect(repaired.phase == .finished)
    }

    @Test func resetKeepsReservationUntilSuccessAndBlocksStaleFinish() throws {
        let first = try running()
        var attempts = 0
        let result = try store.release(first.id, phase: .running) { _, _ in
            attempts += 1
            let waiting = try store.change { try $0.claim(job("two"), pressure: nil) }
            #expect(waiting.phase == .queued)
            if attempts == 1 { throw RunProblem("Try again.") }
        }
        #expect(result.phase == .finished)
        #expect(attempts == 2)
        let next = try store.change { try $0.claim(job("two"), pressure: nil) }
        #expect(next.device == first.device)
        #expect(throws: RunProblem.self) { try store.finish(first.id) }
        #expect(try store.read().occupant(try #require(first.device))?.id == next.id)
    }

    @Test func cleanupBelowTargetStillAdmitsAPreviouslyQueuedPair() throws {
        let released = try running()
        _ = try store.release(released.id, phase: .running) { _, _ in }
        var pair = job("pair")
        pair.companion = profile
        let pending = try store.change {
            $0.devices.append(device())
            $0.limits.minimumGB = Int.max
            $0.limits.cleanLowDisk = true
            return try $0.claim(pair, pressure: "Below the previous disk minimum.")
        }
        try store.relieveDisk()
        let state = try store.read()
        #expect(state.runs.first?.removedBuild == true)
        #expect(state.limits.belowMinimum(store.freeGB()))
        let next = try store.change { ledger in
            let pressure = ledger.limits.pauseReason(cpu: 10, memory: false)
            return try ledger.claim(pair, pressure: pressure)
        }
        #expect(next.id == pending.id)
        #expect(next.phase == .building && next.reason == nil)
        #expect(next.deviceIDs.count == 2)
    }

    @Test func capacityAndPressureOnlyPauseNewWork() throws {
        let run = try running()
        var ledger = try store.read()
        ledger.devices.append(device())
        let limits = ledger.limits
        #expect(limits.pauseReason(cpu: 84, memory: false) == nil)
        for reason in [
            limits.pauseReason(cpu: 85, memory: false),
            limits.pauseReason(cpu: 10, memory: true),
            limits.pauseReason(cpu: nil, memory: false),
        ] {
            #expect(reason != nil)
            #expect(try ledger.claim(job("next"), pressure: reason).phase == .queued)
        }
        ledger.limits.parallel = 1
        #expect(try ledger.claim(job("next"), pressure: nil).phase == .queued)
        ledger.limits.parallel = 2
        #expect(try ledger.claim(job("next"), pressure: nil).phase == .building)
        #expect(ledger.runs.first == run)
    }

    @Test func cleanupOnlyRemovesReleasedBuild() throws {
        let first = try running()
        let second = try running("second")
        let other = temporary.url.appending(path: "Shared")
        try Data("shared".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(
            at: store.build(first.id).appending(path: "link"),
            withDestinationURL: other
        )
        try store.change { $0.limits.cleanReleased = true }
        let released = try store.release(first.id, phase: .running) { _, _ in }
        #expect(released.removedBuild)
        #expect(!FileManager.default.fileExists(atPath: store.build(first.id).path))
        #expect(FileManager.default.fileExists(atPath: store.build(second.id).path))
        #expect(try Data(contentsOf: other) == Data("shared".utf8))
        #expect(throws: RunProblem.self) { try store.removeBuild(second.id, trigger: .manual) }
    }

    @Test(arguments: [".git", "report.json"])
    func protectedFilesExplainWhyCleanupSkippedTheRun(_ marker: String) throws {
        let run = try running()
        let folder = store.build(run.id).appending(path: "nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: marker)
        try Data([1]).write(to: file)
        try store.change {
            $0.limits.cleanReleased = true
            $0.limits.cleanLowDisk = true
            $0.limits.minimumGB = Int.max
        }
        let released = try store.release(run.id, phase: .running) { _, _ in }
        #expect(released.build == nil)
        #expect(released.reason?.contains(marker == ".git" ? "Git checkout" : "saved report") == true)
        try store.relieveDisk()
        #expect(try Data(contentsOf: file) == Data([1]))
        #expect(try !store.read().runs[0].removedBuild)
    }

    @Test func cleanupLockProtectsPinningWithoutBlockingOtherRuns() throws {
        let first = try running()
        _ = try store.release(first.id, phase: .running) { _, _ in }
        try store.withBuildLock(first.id) {
            #expect(throws: RunProblem.self) { try store.setKeepBuild(first.id, keep: true) }
            #expect(throws: RunProblem.self) { try store.removeBuild(first.id, trigger: .manual) }
            let next = try running("second")
            _ = try store.release(next.id, phase: .running) { _, _ in }
            try store.removeBuild(next.id, trigger: .manual)
        }
        try store.setKeepBuild(first.id, keep: true)
        #expect(throws: RunProblem.self) { try store.removeBuild(first.id, trigger: .manual) }
        #expect(try store.read().runs.map(\.removedBuild) == [false, true])
    }

    @Test func unreadableSessionRecordDoesNotPreventLowDiskBuildCleanup() throws {
        let run = try running()
        _ = try store.release(run.id, phase: .running) { _, _ in }
        try store.change {
            $0.limits.cleanScratch = true
            $0.limits.cleanLowDisk = true
            $0.limits.minimumGB = Int.max
        }
        let session = store.root.appending(component: "sessions.json")
        try Data("unreadable".utf8).write(to: session)
        #expect(throws: (any Error).self) { try store.relieveDisk() }
        #expect(try store.read().runs[0].removedBuild)
        #expect(try Data(contentsOf: session) == Data("unreadable".utf8))
    }

    @Test func diskChecksDoNotReuseAReadingAfterTheFolderDisappears() throws {
        let store = self.store
        _ = try store.read()
        #expect(store.freeGB() != nil)
        let other = temporary.url.appending(path: "moved")
        try FileManager.default.moveItem(at: store.root, to: other)
        #expect(store.freeGB() == nil)
        try FileManager.default.moveItem(at: other, to: store.root)
        #expect(store.freeGB() != nil)
    }

    @Test func lowDiskProtectsPinsEditsAndReplacements() throws {
        let first = try running()
        let second = try running("two")
        let nested = store.build(first.id).appending(path: "nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        _ = try store.release(first.id, phase: .running) { _, _ in }
        _ = try store.release(second.id, phase: .running) { _, _ in }
        try Data().write(to: nested.appending(path: "added"))
        try store.change {
            $0.runs[1].keepBuild = true
            $0.limits.cleanLowDisk = true
            $0.limits.minimumGB = Int.max
        }
        try store.relieveDisk()
        #expect(try !store.read().runs.contains { $0.removedBuild })
        try store.change { $0.runs[1].keepBuild = false }
        try store.relieveDisk()
        #expect(try store.read().runs.map(\.removedBuild) == [false, true])
        try FileManager.default.moveItem(at: store.build(first.id), to: temporary.url.appending(path: "moved"))
        try FileManager.default.createSymbolicLink(at: store.build(first.id), withDestinationURL: temporary.url)
        #expect(throws: RunProblem.self) { try store.removeBuild(first.id, trigger: .manual) }
    }

    @Test func manualCleanupRejectsNestedEditsEvenWhenTheRootIsUnchanged() throws {
        let run = try running()
        let root = store.build(run.id)
        let nested = root.appending(path: "Products")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let file = nested.appending(path: "result")
        try Data([1]).write(to: file)
        _ = try store.release(run.id, phase: .running) { _, _ in }
        let original = try FileStamp(root)
        try Data([2, 3]).write(to: file, options: .atomic)
        #expect(try FileStamp(root) == original)
        #expect(throws: RunProblem.self) { try store.removeBuild(run.id, trigger: .manual) }
        #expect(try Data(contentsOf: file) == Data([2, 3]))
        #expect(try !store.read().runs[0].removedBuild)
    }

    @Test func registeredScratchWaitsForLowSpaceAfterSessionEnd() throws {
        let run = try running()
        let file = store.scratch(run.id).appending(component: "temporary")
        try Data([1]).write(to: file)
        try store.track(run.id, name: "temporary")
        try store.change {
            $0.limits.cleanScratch = true
            $0.limits.minimumGB = 0
        }
        _ = try store.release(run.id, phase: .running) { _, _ in }
        try store.end("session")
        #expect(try Data(contentsOf: file) == Data([1]))
        try store.change { $0.limits.minimumGB = Int.max }
        try store.relieveDisk()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func endOnlyRemovesExplicitUnchangedFilesAfterTheLastRun() throws {
        let first = try running()
        let second = try running("two")
        let folder = store.scratch(first.id)
        for name in ["temp", "edited", "untracked", "link"] {
            try Data().write(to: folder.appending(component: name))
            if name != "untracked" { try store.track(first.id, name: name) }
        }
        #expect(throws: RunProblem.self) { try store.track(first.id, name: "../temp") }
        try Data([1]).write(to: folder.appending(path: "edited"))
        try FileManager.default.removeItem(at: folder.appending(path: "link"))
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "link"),
            withDestinationURL: temporary.url
        )
        try store.change {
            $0.limits.cleanScratch = true
            $0.limits.minimumGB = Int.max
        }
        _ = try store.release(first.id, phase: .running) { _, _ in }
        #expect(throws: RunProblem.self) { try store.end("session") }
        _ = try store.release(second.id, phase: .running) { _, _ in }
        try store.end("session")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(left) == ["edited", "untracked", "link"])
        #expect(throws: RunProblem.self) { try store.change { try $0.claim(job("later"), pressure: nil) } }
    }

    @Test func archiveIncludesDraftsAndRefusesLinks() throws {
        let run = try running()
        let app = temporary.url.appending(path: "Containers/Data/Application/App")
        let draft = app.appending(path: ReportFolder.path + "/report/draft")
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        try Data("note".utf8).write(to: draft.appending(path: "note.txt"))
        try store.saveReports(from: temporary.url, run: run.id)
        let saved = try FileManager.default.subpathsOfDirectory(atPath: store.reports(run.id).path)
        #expect(saved.contains { $0.hasSuffix("draft/note.txt") })
        try FileManager.default.createSymbolicLink(
            at: draft.appending(path: "unsafe"),
            withDestinationURL: temporary.url
        )
        #expect(throws: RunProblem.self) { try store.saveReports(from: temporary.url, run: run.id) }
    }

    @Test func archiveIncludesStandaloneDraftsFromBothLayouts() throws {
        let run = try running()
        let app = temporary.url.appending(path: "Containers/Data/Application/App")
        let files = FileManager.default
        for kit in [HubMessage.kitFolder, HubMessage.earlierKitFolder] {
            let draft = app.appending(path: kit + "/draft")
            try files.createDirectory(at: draft, withIntermediateDirectories: true)
            try Data(kit.utf8).write(to: draft.appending(path: "annotations.json"))
            try Data([17, 24]).write(to: draft.appending(path: "screen.png"))
        }
        let count = try store.saveReports(from: temporary.url, run: run.id)
        #expect(count == 2)
        let archive = store.reports(run.id)
        let paths = try files.subpathsOfDirectory(atPath: archive.path)
        let notes = try paths.filter { $0.hasSuffix("/annotations.json") }.map {
            try String(contentsOf: archive.appending(path: $0), encoding: .utf8)
        }
        #expect(Set(notes) == [HubMessage.kitFolder, HubMessage.earlierKitFolder])
        let images = try paths.filter { $0.hasSuffix("/screen.png") }.map {
            try Data(contentsOf: archive.appending(path: $0))
        }
        #expect(images == [Data([17, 24]), Data([17, 24])])
        let unsafe = app.appending(path: HubMessage.earlierKitFolder + "/draft/link")
        try files.createSymbolicLink(at: unsafe, withDestinationURL: temporary.url)
        #expect(throws: RunProblem.self) { try store.saveReports(from: temporary.url, run: run.id) }
    }

    @Test func interruptedBuildNeverBecomesAvailableByItself() throws {
        try store.change { ledger in
            ledger.devices = [device()]
            _ = try ledger.claim(job("one"), pressure: nil)
            ledger.runs[0].worker = Int32.max
        }
        let state = try store.read()
        #expect(state.runs[0].phase == .isolated)
        #expect(state.runs[0].keepBuild)
        #expect(try store.change { try $0.claim(job("two"), pressure: nil) }.phase == .queued)
    }

    @Test func anotherBootInvalidatesTheReset() throws {
        let owned = device()
        let actual = RunXcode.Inventory.Device(
            udid: owned.id,
            name: owned.name,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro",
            dataPath: "/devices/\(owned.id.uuidString)/data",
            lastUsedAt: "changed",
            state: "Shutdown",
            isAvailable: true
        )
        let inventory = RunXcode.Inventory(
            runtimes: [],
            devices: ["com.apple.CoreSimulator.SimRuntime.iOS-26-4": [actual]]
        )
        #expect(try !inventory.ready(owned))
    }

    @Test func wrongIdentityAndCorruptStateFailClosed() throws {
        let owned = device()
        let actual = RunXcode.Inventory.Device(
            udid: owned.id,
            name: "Personal",
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro",
            dataPath: "/devices/\(owned.id.uuidString)/data",
            state: "Shutdown",
            isAvailable: true
        )
        let inventory = RunXcode.Inventory(
            runtimes: [],
            devices: ["com.apple.CoreSimulator.SimRuntime.iOS-26-4": [actual]]
        )
        #expect(throws: RunProblem.self) { try inventory.verified(owned) }
        _ = try running()
        try Data("no".utf8).write(to: store.root.appending(path: "pool.json"))
        #expect(throws: DecodingError.self) { try store.read() }
        #expect(throws: RunProblem.self) { try SimulatorCommand.execute(["finish", "booted"], store: store) }
    }
}
#endif
