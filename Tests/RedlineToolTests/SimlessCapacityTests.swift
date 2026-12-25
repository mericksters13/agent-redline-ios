#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import RedlineTool

struct SimlessCapacityTests {
    private let temporary = TemporaryFolder("SimlessCapacityTests")
    private var store: RunStore { RunStore(HubPaths(root: temporary.url)) }
    private var cache: URL { temporary.url.appending(path: "cache") }

    private func runMarker(for project: URL) throws -> URL {
        let folder = cache.appending(path: "work/\(SimlessLease.worktreeKey(project))-\(project.lastPathComponent)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "run.json")
    }

    private func compilerLock(_ name: String) throws -> Int32 {
        let folder = cache.appending(path: "locks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appending(component: "build-\(name).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RunProblem("Cannot create the test lock.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw RunProblem("The test lock was already in use.")
        }
        return fd
    }

    @Test func fourteenClientsReserveOnlyTwoSlots() async throws {
        let home = temporary.url
        let cache = cache
        let leases = try await withThrowingTaskGroup(of: SimlessLease?.self) { group in
            for i in 0..<14 {
                group.addTask {
                    let store = RunStore(HubPaths(root: home))
                    return try store.claimSimless(
                        root: home.appending(path: "project-\(i)"),
                        cache: cache,
                        compilerCount: 8
                    )
                }
            }
            var acquired: [SimlessLease] = []
            for try await result in group {
                if let result { acquired.append(result) }
            }
            return acquired
        }
        #expect(leases.count == 2)
        #expect(try store.simlessUsage() == 2)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        let other = home.appending(path: "other")
        #expect(try store.claimSimless(root: other, cache: cache, compilerCount: 2) == nil)
        leases.first?.release()
        #expect(try store.simlessUsage() == 1)
        for lease in leases { lease.release() }
        #expect(try store.simlessUsage() == 0)
        #expect(try store.claimSimless(root: other, cache: cache, compilerCount: 2) != nil)
    }

    @Test func stalledWriterTimesOutAndTheSameQueueCanBeLockedAgain() throws {
        try FileManager.default.createDirectory(at: temporary.url, withIntermediateDirectories: true)
        let url = temporary.url.appending(component: "writer.lock")
        let held = open(url.path, O_CREAT | O_RDWR, 0o600)
        try #require(held >= 0)
        defer { close(held) }
        let contender = open(url.path, O_RDWR)
        try #require(contender >= 0)
        defer { close(contender) }
        try RunStore.lockQueue(held, name: "writer")
        #expect(throws: RunProblem.self) {
            try RunStore.lockQueue(contender, name: "writer", timeout: .milliseconds(25))
        }
        #expect(flock(held, LOCK_UN) == 0)
        try RunStore.lockQueue(contender, name: "writer", timeout: .zero)
    }

    @Test func invalidCompilerCountsCannotHoldAReservation() throws {
        for count in [-1, 0] {
            #expect(throws: RunProblem.self) {
                try store.claimSimless(root: temporary.url, cache: cache, compilerCount: count)
            }
            #expect(try store.simlessUsage() == 0)
        }
        #expect(try store.claimSimless(root: temporary.url, cache: cache, compilerCount: 1) != nil)
    }

    @Test func aliasesShareOneReservationAndStaleFilesDoNotHoldIt() throws {
        let project = temporary.url.appending(path: "project")
        let alias = temporary.url.appending(path: "alias")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: project)
        let lease = try #require(try store.claimSimless(root: project, cache: cache, compilerCount: 2))
        #expect(try store.claimSimless(root: alias, cache: cache, compilerCount: 2) == nil)
        lease.release()
        let next = try #require(try store.claimSimless(root: alias, cache: cache, compilerCount: 2))
        lease.release()
        #expect(try store.claimSimless(root: project, cache: cache, compilerCount: 2) == nil)
        withExtendedLifetime(next) {}
    }

    @Test func foreignWorktreeLockBlocksOnlyItsOwnProject() throws {
        #expect(SimlessLease.worktreeKey(URL(filePath: "/")) == "af63a24c86")
        let project = temporary.url.appending(path: "project")
        let key = SimlessLease.worktreeKey(project)
        let fd = try compilerLock(key)
        #expect(try store.claimSimless(root: project, cache: cache) == nil)
        #expect(try store.claimSimless(root: project, building: false, cache: cache) == nil)
        let available = try #require(try store.claimSimless(root: temporary.url, cache: cache))
        available.release()
        close(fd)

        let lease = try #require(try store.claimSimless(root: project, cache: cache))
        // A child process can acquire its own worktree lock after the probe.
        let child = try compilerLock(key)
        close(child)
        withExtendedLifetime(lease) {}
    }

    @Test func occupiedCompilerSlotsAllowNonBuildChecks() throws {
        let project = temporary.url.appending(path: "project")
        let other = temporary.url.appending(path: "other")
        let first = try compilerLock("0")
        defer { close(first) }
        #expect(try store.claimSimless(root: project, cache: cache, compilerCount: 1) == nil)
        let second = try compilerLock("1")
        #expect(try store.claimSimless(root: project, cache: cache, compilerCount: 2) == nil)
        #expect(try store.claimSimless(root: project, building: false, cache: cache) != nil)
        close(second)

        let lease = try #require(try store.claimSimless(root: project, cache: cache, compilerCount: 2))
        #expect(try store.claimSimless(root: other, cache: cache, compilerCount: 2) == nil)
        withExtendedLifetime(lease) {}
    }

    @Test(arguments: ["unit", "ui"])
    func liveTestHostsProtectOnlyTheirWorktreeAndStaleMarkersStayIntact(kind: String) throws {
        let project = temporary.url.appending(path: "project")
        let marker = try runMarker(for: project)
        for pid in [getpid(), Int32.max] {
            let data = try JSONSerialization.data(withJSONObject: [
                "worktree": project.path, "kind": kind, "pid": pid, "hosts": 1, "started": 0,
            ])
            try data.write(to: marker)
            if pid == getpid() {
                #expect(try store.claimSimless(root: project, cache: cache) == nil)
                #expect(try store.claimSimless(root: project, building: false, cache: cache) == nil)
                #expect(try store.claimSimless(root: temporary.url, cache: cache) != nil)
            } else {
                #expect(try store.claimSimless(root: project, cache: cache) != nil)
            }
            #expect(try Data(contentsOf: marker) == data)
        }
    }

    @Test func unreadableOrIncompleteRunMarkersAreBusy() throws {
        let project = temporary.url.appending(path: "project")
        let marker = try runMarker(for: project)
        let stale = Data(#"{"pid":2147483647,"kind":"unit","worktree":"project"}"#.utf8)
        for data in [Data(), Data("{".utf8), stale + Data(repeating: 32, count: 16_384)] {
            try data.write(to: marker)
            #expect(try store.claimSimless(root: project, cache: cache) == nil)
        }
        let target = temporary.url.appending(path: "other")
        try stale.write(to: target)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: target)
        #expect(try store.claimSimless(root: project, cache: cache) == nil)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        #expect(try store.claimSimless(root: project, cache: cache) == nil)
    }

    @Test func lowerLimitsDoNotHideExistingHostsOrBuilds() throws {
        try store.change { ledger in
            ledger.limits.simlessBuilds = 1
            ledger.limits.simlessHosts = 1
        }
        let folder = store.root.appending(path: "simless-v1")
        let saved = try JSONDecoder().decode(
            [String: Int].self,
            from: Data(contentsOf: folder.appending(component: "limits.json"))
        )
        #expect(saved == ["simlessBuilds": 1, "simlessHosts": 1])
        try Data("1".utf8).write(to: folder.appending(component: "legacy.json"))
        for i in [0, 31] {
            try Data("{}".utf8).write(to: folder.appending(component: "build-\(i).json"))
        }
        let fd = open(folder.appending(component: "host-31.lock").path, O_RDWR | O_CREAT, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let counts = try store.simlessCounts()
        #expect(counts.builds == 2)
        #expect(counts.hosts == 2)
        #expect(flock(fd, LOCK_UN) == 0)
        #expect(try store.simlessCounts().hosts == 1)
        #expect(try store.simlessCounts().builds == 2)
        #expect(throws: RunProblem.self) { try store.change { $0.limits.simlessBuilds = 0 } }
        #expect(try store.read().limits.simlessBuilds == 1)
    }

    @Test func higherBuildLimitChangesCommandReservations() throws {
        try store.change { $0.limits.simlessBuilds = 3 }
        var held = [SimlessLease]()
        for i in 0..<3 {
            let project = temporary.url.appending(component: "tree-\(i)")
            held.append(try #require(try store.claimSimless(root: project, cache: cache, compilerCount: 8)))
        }
        #expect(try store.claimSimless(root: temporary.url, cache: cache, compilerCount: 8) == nil)
        try store.change { $0.limits.simlessBuilds = 1 }
        held.removeFirst().release()
        #expect(try store.claimSimless(root: temporary.url, cache: cache, compilerCount: 8) == nil)
        for lease in held { lease.release() }
        #expect(try store.claimSimless(root: temporary.url, cache: cache, compilerCount: 8) != nil)
    }

    @Test func symlinkCannotSupplyAReservation() throws {
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        let link = store.root.appending(path: "simless-slot-0.lock")
        let target = temporary.url.appending(path: "target")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: RunProblem.self) {
            try store.claimSimless(root: temporary.url, cache: cache, compilerCount: 2)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}
#endif
