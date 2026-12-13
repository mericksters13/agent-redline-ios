#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct PairedRunTests {
    private let temporary = TemporaryFolder("PairedRunTests")
    private var store: RunStore { RunStore(HubPaths(root: temporary.url)) }
    private let phone = SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-27-0")
    private let watch = SimulatorProfile(type: "Apple-Watch-Series-11-46mm", runtime: "watchOS-27-0")
    private let pad = SimulatorProfile(type: "iPad-Air-11-inch-M4", runtime: "iOS-27-0")

    private func owned(_ profile: SimulatorProfile) -> ManagedSimulator {
        ManagedSimulator(id: UUID(), name: "Redline " + UUID().uuidString, profile: profile)
    }

    private func job(_ key: String) -> RunRequest {
        RunRequest(
            key: key,
            session: "test",
            agent: "Agent",
            task: "Log a lap",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: phone,
            companion: watch
        )
    }

    @Test func retryAnIncompleteXcodeListOnceBeforeBuilding() throws {
        let device = owned(phone)
        let placeholder = "{ platform:iOS Simulator, id:placeholder, name:Any iOS Simulator Device }"
        let exact = "{ platform:iOS Simulator, arch:arm64, id:\(device.id), name:Redline }"
        var logs: [String] = []
        try RunXcode.checkDestinations([device], platform: "iOS Simulator") { log in
            logs.append(log)
            return logs.count == 1 ? placeholder : exact
        }
        #expect(logs == ["destinations.log", "destinations-retry.log"])
        logs.removeAll()
        try RunXcode.checkDestinations([device], platform: "iOS Simulator") { log in
            logs.append(log)
            return exact
        }
        #expect(logs == ["destinations.log"])
    }

    @Test func requireAllDestinationsTogetherAndRejectIncompatibleDevices() {
        let devices = [owned(phone), owned(pad)]
        let first = "{ platform:iOS Simulator, id:\(devices[0].id), name:Redline }"
        let second = "{ platform:iOS Simulator, id:\(devices[1].id), name:Redline }"
        for invalid in [
            second, "\(first)\nDestinations incompatible with the scheme:\n\(second)",
            "\(first)\nIneligible destinations for the scheme:\n\(second)", "\(first)\n\(second) error:Unsupported",
        ] {
            var attempts = 0
            #expect(throws: RunProblem.self) {
                try RunXcode.checkDestinations(devices, platform: "iOS Simulator") { _ in
                    attempts += 1
                    return attempts == 1 ? first : invalid
                }
            }
            #expect(attempts == 2)
        }
    }

    @Test func missingMemberNeverReservesEitherHalf() throws {
        for available in [phone, watch] {
            var ledger = RunLedger(devices: [owned(available)])
            let waiting = try ledger.claim(job("one"), pressure: nil)
            #expect(waiting.phase == .queued)
            #expect(waiting.deviceIDs.isEmpty)
            #expect(ledger.simulatorCount == 0)
            ledger.devices.append(owned(available == watch ? phone : watch))
            let started = try ledger.claim(job("one"), pressure: nil)
            #expect(started.id == waiting.id)
            #expect(started.deviceIDs.count == 2)
            #expect(ledger.activeCount == 1)
            #expect(ledger.simulatorCount == 2)
            #expect(try ledger.reservation(started.id, phase: .building).map(\.profile) == [phone, watch])
            for id in started.deviceIDs { #expect(ledger.occupant(id)?.id == started.id) }
            var different = job("one")
            different.companion = nil
            #expect(throws: RunProblem.self) { try ledger.claim(different, pressure: nil) }
        }
    }

    @Test func aWaitingPairDoesNotBlockAnAvailableSingleRun() throws {
        var ledger = RunLedger(devices: [owned(phone)])
        _ = try ledger.claim(job("pair"), pressure: nil)
        ledger.runs[0].waitingUntil = .distantFuture
        var single = job("single")
        single.companion = nil
        #expect(try ledger.claim(single, pressure: nil).phase == .building)
        #expect(ledger.runs[0].deviceIDs.isEmpty)
    }

    @Test func matchingAndCapacityIncludeEveryMember() throws {
        var ledger = RunLedger(devices: [owned(phone), owned(watch), owned(phone), owned(watch)])
        ledger.limits.parallel = 1
        #expect(try ledger.claim(job("one"), pressure: nil).deviceIDs.isEmpty)
        ledger.limits.parallel = 4
        let first = try ledger.claim(job("one"), pressure: nil)
        #expect(try ledger.claim(job("two"), pressure: nil).phase == .queued)
        ledger.runs[0].phase = .running
        ledger.limits.parallel = 3
        #expect(try ledger.claim(job("two"), pressure: nil).deviceIDs.isEmpty)
        ledger.limits.parallel = 4
        let second = try ledger.claim(job("two"), pressure: nil)
        #expect(Set(first.deviceIDs + second.deviceIDs).count == 4)
        #expect(ledger.activeCount == 2)
        #expect(ledger.simulatorCount == 4)
    }

    @Test func concurrentPairRequestsNeverSplitOwnership() async throws {
        let store = store
        try store.change { $0.devices = [owned(phone), owned(watch)] }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                let request = job("worker-\(i)")
                group.addTask { _ = try store.change { try $0.claim(request, pressure: nil) } }
            }
            try await group.waitForAll()
        }
        let ledger = try store.read()
        #expect(ledger.runs.filter { $0.deviceIDs.count == 2 }.count == 1)
        #expect(ledger.runs.filter { $0.deviceIDs.isEmpty }.count == 11)
    }

    @Test func failedResetHoldsBothUntilRecoveryAndNeverResetsANewRun() throws {
        let first = try store.change { ledger in
            ledger.devices = [owned(phone), owned(watch)]
            let run = try ledger.claim(job("first"), pressure: nil)
            ledger.runs[0].phase = .running
            return run
        }
        try store.prepare(first.id)
        var tries = 0
        let failed = try store.release(first.id, phase: .running) { members, _ in
            tries += 1
            #expect(members.map(\.id) == first.deviceIDs)
            let next = try store.change { try $0.claim(job("second"), pressure: nil) }
            #expect(next.deviceIDs.isEmpty)
            throw RunProblem("Watch reset failed.")
        }
        #expect(tries == 2)
        #expect(failed.phase == .isolated)
        #expect(failed.released == nil)
        for id in first.deviceIDs { #expect(try store.read().occupant(id)?.id == first.id) }
        #expect(throws: RunProblem.self) { try store.end("test") }
        #expect(throws: RunProblem.self) { try store.removeBuild(first.id, trigger: .manual) }
        _ = try store.release(first.id, phase: .isolated) { _, _ in }
        let second = try store.change { try $0.claim(job("second"), pressure: nil) }
        #expect(second.deviceIDs == first.deviceIDs)
        #expect(throws: RunProblem.self) { try store.finish(first.id, retry: true) }
        #expect(try store.read().reservation(second.id, phase: .building).count == 2)
    }

    @Test func failedFinalWriteAllowsRecoveryWhileTheHubIsStillRunning() throws {
        let first = try store.change { ledger in
            ledger.devices = [owned(phone), owned(watch)]
            let run = try ledger.claim(job("first"), pressure: nil)
            ledger.runs[0].phase = .running
            return run
        }
        try store.prepare(first.id)
        let files = FileManager.default
        let path = store.root.path(percentEncoded: false)
        // Make only the final atomic write fail. Keep the existing lock and ledger readable.
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        #expect(throws: (any Error).self) {
            try store.release(first.id, phase: .running) { _, _ in
                #expect(try store.read().runs[0].phase == .resetting)
                try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
            }
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        let held = try store.read()
        #expect(held.runs[0].phase == .isolated)
        #expect(held.runs[0].keepBuild)
        for id in first.deviceIDs { #expect(held.occupant(id)?.id == first.id) }
        let recovered = try store.release(first.id, phase: .isolated) { members, _ in
            #expect(members.map(\.id) == first.deviceIDs)
        }
        #expect(recovered.phase == .finished)
        #expect(!files.fileExists(atPath: store.resetLock(first.id)))
        #expect(try store.read().simulatorCount == 0)
    }

    @Test func rejectExternalOrAmbiguousPairs() throws {
        let members = [owned(phone), owned(watch)]
        let id = UUID()
        let pair = RunXcode.Inventory.Pair(
            phone: .init(udid: members[0].id),
            watch: .init(udid: members[1].id),
            state: "(active, connected)"
        )
        var inventory = RunXcode.Inventory(runtimes: [], devices: [:])
        #expect(throws: RunProblem.self) { try inventory.checkPairs(members, expected: nil) }
        inventory.pairs = [id.uuidString: pair]
        try inventory.checkPairs(members, expected: id)
        #expect(throws: RunProblem.self) { try inventory.checkPairs([members[0]], expected: nil) }
        #expect(throws: RunProblem.self) { try inventory.checkPairs(members, expected: UUID(), allowUnpaired: true) }
        #expect(throws: RunProblem.self) { try inventory.checkPairs([members[0], owned(watch)], expected: id) }
        inventory.pairs?[UUID().uuidString] = pair
        #expect(throws: RunProblem.self) { try inventory.checkPairs(members, expected: id) }
        inventory.pairs = [:]
        try inventory.checkPairs(members, expected: id, allowUnpaired: true)
        #expect(throws: RunProblem.self) { try inventory.checkPairs(members, expected: id) }
    }

    @Test func invalidPairNeverEntersTheQueue() throws {
        var ledger = RunLedger()
        for primary in [pad, watch] {
            var invalid = job("bad")
            invalid.profile = primary
            #expect(throws: RunProblem.self) { try ledger.claim(invalid, pressure: nil) }
        }
        #expect(ledger.runs.isEmpty)
        #expect(watch.label.contains("watchOS 27.0"))
        #expect(throws: RunProblem.self) {
            try SimulatorCommand.execute(["run", "--companion-type", watch.type], store: store)
        }
    }

    @Test func twoIOSDevicesMustHaveDifferentIdentifiers() throws {
        var ledger = RunLedger(devices: [owned(phone)])
        var double = job("double")
        double.companion = phone
        #expect(try ledger.claim(double, pressure: nil).deviceIDs.isEmpty)
        ledger.devices.append(owned(phone))
        let assigned = try ledger.claim(double, pressure: nil)
        #expect(Set(assigned.deviceIDs).count == 2)
        #expect(!assigned.request.pairsWatch)
        ledger.runs[0].companionDevice = assigned.device
        #expect(throws: RunProblem.self) { try ledger.reservation(assigned.id, phase: .building) }
    }

    @Test func conflictingOwnerStopsBothResets() throws {
        var ledger = RunLedger(devices: [owned(phone), owned(watch)])
        let run = try ledger.claim(job("first"), pressure: nil)
        var conflicting = run
        conflicting.id = UUID()
        conflicting.request.key = "second"
        ledger.runs.append(conflicting)
        for key in [run.id, conflicting.id] {
            #expect(throws: RunProblem.self) { try ledger.reservation(key, phase: .building) }
        }
    }

    @Test func standaloneWatchAndMixedIOSProfileUseTheirOwnSlots() throws {
        var ledger = RunLedger(devices: [owned(watch), owned(phone), owned(pad)])
        ledger.limits.parallel = 3
        var withoutPhone = job("standalone")
        withoutPhone.profile = watch
        withoutPhone.companion = nil
        let first = try ledger.claim(withoutPhone, pressure: nil)
        #expect(first.deviceIDs == [ledger.devices[0].id])
        ledger.runs[0].phase = .running
        var mixed = job("mixed")
        mixed.companion = pad
        let second = try ledger.claim(mixed, pressure: nil)
        #expect(second.deviceIDs == [ledger.devices[1].id, ledger.devices[2].id])
        #expect(ledger.simulatorCount == 3)
    }

    @Test func snapshotRejectsMissingMemberBeforeRunningSimulatorCommands() throws {
        var request = job("one")
        request.companion = nil
        let run = try store.change { ledger in
            ledger.devices = [owned(phone)]
            return try ledger.claim(request, pressure: nil)
        }
        for member in ["primary", "companion", "all"] {
            #expect(throws: RunProblem.self) {
                try SimulatorCommand.execute(["snapshot", run.id.uuidString, member], store: store)
            }
        }
    }

    @Test func wrongCompanionBundleAndRuntimeAreRejected() throws {
        let folder = temporary.url.appending(path: "Demo.app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "example.com.watch", "UIDeviceFamily": [4],
            "WKCompanionAppBundleIdentifier": "example.com", "DTPlatformName": "watchsimulator",
            "MinimumOSVersion": "11.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(
            to: folder.appending(path: "Info.plist")
        )
        let watch = self.watch
        let parent = temporary.url
        _ = try RunXcode.Product(in: parent, profile: watch, phoneBundle: "example.com")
        #expect(throws: RunProblem.self) { try RunXcode.Product(in: parent, profile: watch, phoneBundle: "different") }
        var earlier = watch
        earlier.runtime = "watchOS-10-0"
        #expect(throws: RunProblem.self) {
            try RunXcode.Product(in: parent, profile: earlier, phoneBundle: "example.com")
        }
    }
}
#endif
