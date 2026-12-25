#if os(macOS)
import Darwin
import Foundation
import Synchronization

/// Held by the Redline process until its Simless command finishes.
///
/// Closing the descriptors also frees both reservations after an unexpected exit.
final class SimlessLease: Sendable {
    private let held = Mutex<[Int32]>([])

    deinit { release() }

    func release() {
        held.withLock { descriptors in
            for descriptor in descriptors { close(descriptor) }
            descriptors.removeAll()
        }
    }

    /// Simless names its worktree lock with the first ten hex digits of FNV-1a.
    static func worktreeKey(_ root: URL) -> String {
        let path = FileStamp.physicalPath(root.resolvingSymlinksInPath().path)
        let value = path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return String(String(value, radix: 16).prefix(10))
    }

    /// Simless releases its build lock before running tests.
    ///
    /// Only a missing marker or a confirmed dead process is safe. Simless removes stale markers.
    fileprivate static func testsBusy(at marker: URL) -> Bool {
        struct TestRun: Decodable {
            let pid: Int32
            let kind: String
            let worktree: String
        }
        let path = FileStamp.physicalPath(marker.path)
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno != ENOENT }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_size > 0, info.st_size <= 16_384
        else { return true }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard let data = try? file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
            let run = try? JSONDecoder().decode(TestRun.self, from: data),
            run.pid > 0, !run.worktree.isEmpty, run.kind == "unit" || run.kind == "ui"
        else { return true }
        return kill(run.pid, 0) == 0 || errno != ESRCH
    }

    /// Probe foreign locks briefly so Simless can acquire them in the child process.
    fileprivate func lock(_ url: URL, probe: Bool = false) throws -> Bool {
        let flags = O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY
        let path = FileStamp.physicalPath(url.path)
        let descriptor = probe ? open(path, O_RDONLY | flags) : open(path, O_RDWR | O_CREAT | flags, 0o600)
        guard descriptor >= 0 else {
            if probe && errno == ENOENT { return true }
            throw RunProblem("Cannot open the Simless lock.")
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else {
            close(descriptor)
            throw RunProblem("Invalid Simless lock.")
        }
        guard flock(descriptor, (probe ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else {
            let failure = errno
            close(descriptor)
            if failure == EWOULDBLOCK { return false }
            throw RunProblem("Cannot check Simless capacity.")
        }
        if probe {
            close(descriptor)
        } else {
            held.withLock { $0.append(descriptor) }
        }
        return true
    }
}

extension RunStore {
    private var simlessFolder: URL { root.appending(path: "simless-v1", directoryHint: .isDirectory) }

    /// The runtime can read this folder without gaining access to session or simulator data.
    ///
    /// Hold the same lock as Simless so new hosts never see a half-saved change.
    func publishSimlessLimits(_ limits: RunLimits, save: () throws -> Void) throws {
        guard RunLimits.simlessRange.contains(limits.simlessBuilds),
            RunLimits.simlessRange.contains(limits.simlessHosts)
        else { throw RunProblem("Invalid Simless limits.") }
        let folder = simlessFolder
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard try FileStamp(folder).isDirectory else { throw RunProblem("Invalid Simless settings folder.") }
        let descriptor = open(
            FileStamp.physicalPath(folder.appending(component: "gate.lock").path),
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK,
            0o600
        )
        guard descriptor >= 0 else { throw RunProblem("Cannot open the Simless settings lock.") }
        defer { close(descriptor) }
        try Self.lockQueue(descriptor, name: "Simless settings", timeout: .seconds(2))
        let url = folder.appending(component: "limits.json")
        let old = try? Data(contentsOf: url)
        let data = try JSONEncoder().encode([
            "simlessBuilds": limits.simlessBuilds, "simlessHosts": limits.simlessHosts,
        ])
        try data.write(to: url, options: .atomic)
        do { try save() } catch {
            if let old { try old.write(to: url, options: .atomic) } else { try FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// Saved build assignments and running processes outlive their launching commands.
    ///
    /// Probe all slots, including work draining after a limit reduction.
    func simlessCounts() throws -> (builds: Int, hosts: Int) {
        let folder = simlessFolder
        let probe = SimlessLease()
        var builds = 0
        let legacy = folder.appending(component: "legacy.json")
        var hosts = 0
        if FileManager.default.fileExists(atPath: legacy.path) {
            hosts = try JSONDecoder().decode(Int.self, from: Data(contentsOf: legacy))
            guard hosts >= 0, hosts <= Int(Int32.max) else { throw RunProblem("Invalid Simless host count.") }
        }
        for i in 0..<RunLimits.simlessRange.upperBound {
            if FileManager.default.fileExists(atPath: folder.appending(component: "build-\(i).json").path) {
                builds += 1
            }
            if try !probe.lock(folder.appending(component: "host-\(i).lock"), probe: true) { hosts += 1 }
        }
        return (builds, hosts)
    }

    /// Only ask the local managed installation to retire unused folders.
    ///
    /// No alternate agent PATH or temporary test store can select this tool.
    func maintainSimless() {
        let home = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
        let expected = home.appending(path: "Library/Application Support/Redline/runs")
        guard root.standardizedFileURL.path == expected.standardizedFileURL.path,
            FileManager.default.fileExists(atPath: simlessFolder.appending(component: "legacy.json").path)
        else { return }
        let command = home.appending(path: ".local/bin/simless")
        let process = Process()
        process.executableURL = command
        process.arguments = ["redline-maintain"]
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// Count current reservations without creating files or treating an old lock file as active.
    func simlessUsage() throws -> Int {
        let probe = SimlessLease()
        var used = 0
        for index in 0..<RunLimits.simlessRange.upperBound {
            if try !probe.lock(simlessSlot(index), probe: true) { used += 1 }
        }
        return used
    }

    private func simlessSlot(_ index: Int) -> URL {
        root.appending(component: "simless-slot-\(index).lock")
    }

    /// Share command reservations across Redline clients and allow only one writer in each worktree.
    func claimSimless(
        root project: URL,
        building: Bool = true,
        cache: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/simless"),
        compilerCount: Int? = nil
    ) throws -> SimlessLease? {
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let lease = SimlessLease()
        let canonical = project.resolvingSymlinksInPath()
        let key = SimlessLease.worktreeKey(canonical)
        let marker = cache.appending(path: "work/\(key)-\(canonical.lastPathComponent)/run.json")
        let locks = cache.appending(path: "locks", directoryHint: .isDirectory)
        guard try lease.lock(root.appending(component: "simless-root-\(key).lock")),
            try lease.lock(locks.appending(component: "build-\(key).lock"), probe: true),
            !SimlessLease.testsBusy(at: marker)
        else { return nil }

        let compilers = compilerCount ?? max(1, ProcessInfo.processInfo.activeProcessorCount / 5)
        if building && compilers < 1 { throw RunProblem("Simless build concurrency must be positive.") }
        let limit = try read().limits.simlessBuilds
        guard try simlessUsage() < limit else { return nil }
        let capacity = building ? min(limit, max(0, compilers)) : limit
        for index in 0..<capacity {
            if building, try !lease.lock(locks.appending(component: "build-\(index).lock"), probe: true) { continue }
            if try lease.lock(simlessSlot(index)) { return lease }
        }
        return nil
    }
}
#endif
