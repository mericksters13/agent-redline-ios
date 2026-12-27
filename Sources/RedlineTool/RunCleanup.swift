#if os(macOS)
import CryptoKit
import Darwin
import Foundation

/// lstat never follows the final link.
///
/// A tracked temporary file must still be the same regular
/// file, with one link and unchanged contents and metadata, when the agent ends its session.
struct FileStamp: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let changed: Int
    let fraction: Int
    let isDirectory: Bool
    var tree: String?

    init(_ url: URL) throws {
        var info = stat()
        // A trailing slash tells lstat to follow a directory symlink.
        var path = url.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard lstat(path, &info) == 0 else {
            throw RunProblem("Cannot verify \(url.lastPathComponent).")
        }
        try self.init(info)
    }

    init(_ info: stat) throws {
        isDirectory = info.st_mode & S_IFMT == S_IFDIR
        guard isDirectory || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
        else { throw RunProblem("Links and special files cannot be tracked.") }
        device = info.st_dev
        inode = info.st_ino
        changed = info.st_ctimespec.tv_sec
        fraction = info.st_ctimespec.tv_nsec
    }

    /// macOS exposes these two temporary folders through system links.
    static func physicalPath(_ path: String) -> String {
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return "/private" + path }
        return path
    }

    /// Recheck identity relative to an open folder and never recursively remove a replacement.
    func removeIfUnchanged(_ url: URL) -> Bool {
        guard !isDirectory else { return false }
        let path = Self.physicalPath(url.deletingLastPathComponent().path)
        let directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        let name = url.lastPathComponent
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_dev == device, info.st_ino == inode,
            info.st_ctimespec.tv_sec == changed, info.st_ctimespec.tv_nsec == fraction
        else { return false }
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            return unlinkat(directory, name, AT_NODELETEBUSY | AT_UNIQUE) == 0
        }
        #endif
        if #available(macOS 26, *) {
            return unlinkat(directory, name, AT_NODELETEBUSY) == 0
        }
        // macOS 15 can check current readers but cannot combine that check with unlink.
        var reader: pid_t = 0
        guard
            proc_listpidspath(
                UInt32(PROC_ALL_PIDS),
                0,
                url.path(percentEncoded: false),
                0,
                &reader,
                Int32(MemoryLayout<pid_t>.size)
            ) == 0, isClosedHere(), (try? FileStamp(url)) == self
        else { return false }
        return unlinkat(directory, name, 0) == 0
    }

    /// Check our own file descriptors independently.
    ///
    /// If a descriptor closes during proc_listpidspath, it can skip the rest of that process.
    func isClosedHere() -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd") else { return false }
        for name in names {
            guard let fd = Int32(name) else { continue }
            var info = stat()
            guard fstat(fd, &info) == 0 else {
                if errno == EBADF { continue }
                return false
            }
            if info.st_dev == device && info.st_ino == inode { return false }
        }
        return true
    }

    /// Xcode creates links within its products.
    ///
    /// Record their metadata without following them.
    /// A later edit anywhere in the tree makes a retained build ineligible for deletion.
    static func output(_ url: URL) throws -> Self {
        var stamp = try Self(url)
        guard stamp.isDirectory else { throw RunProblem("Missing build folder.") }
        var hash = SHA256()
        func visit(_ directory: URL) throws {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
                .sorted()
            for name in names {
                let entry = directory.appending(component: name)
                var info = stat()
                if name == ".git" { throw RunProblem("The build contains a Git checkout.") }
                if name == "report.json" { throw RunProblem("The build contains a saved report.") }
                guard lstat(entry.path(percentEncoded: false), &info) == 0,
                    info.st_dev == stamp.device
                else { throw RunProblem("Unrecognized build contents.") }
                let time = info.st_ctimespec
                hash.update(
                    data: Data("\(name.utf8.count):\(name):\(info.st_ino):\(time.tv_sec):\(time.tv_nsec)\n".utf8)
                )
                if info.st_mode & S_IFMT == S_IFDIR { try visit(entry) }
            }
        }
        try visit(url)
        stamp.tree = Data(hash.finalize()).base64EncodedString()
        return stamp
    }
}

extension RunStore {
    func prepare(_ id: UUID) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder(id), withIntermediateDirectories: false)
        for url in [build(id), scratch(id)] {
            try manager.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    func checkFolder(_ id: UUID) throws {
        guard try FileStamp(root).isDirectory, try FileStamp(folder(id)).isDirectory
        else { throw RunProblem("The run folder has changed.") }
    }

    private func temporary(_ id: UUID, _ name: String) throws -> URL {
        try checkFolder(id)
        guard !name.isEmpty, ![".", "..", ".git", "report.json"].contains(name),
            !name.contains("/"), !name.contains("\0"), try FileStamp(scratch(id)).isDirectory
        else { throw RunProblem("Give a single temporary filename in this run's Scratch folder.") }
        return scratch(id).appending(component: name)
    }

    func track(_ id: UUID, name: String) throws {
        try change { ledger in
            let i = try ledger.index(id)
            guard ledger.runs[i].phase == .running else { throw RunProblem("Track files only while running.") }
            let stamp = try FileStamp(temporary(id, name))
            guard !stamp.isDirectory else { throw RunProblem("Track one file at a time.") }
            ledger.runs[i].scratch[name] = stamp
        }
    }

    func end(_ session: String) throws {
        try change { ledger in
            let indices = ledger.runs.indices.filter { ledger.runs[$0].request.session == session }
            guard !indices.isEmpty,
                indices.allSatisfy({ ledger.runs[$0].released != nil || ledger.runs[$0].phase == .cancelled })
            else { throw RunProblem("Finish or cancel all requests for this session first.") }
            let limits = ledger.limits
            for i in indices {
                // Only the chat's own end event can release files attached to an agent.
                if ledger.runs[i].trackingSession != nil {
                    ledger.runs[i].sessionEnded = true
                    continue
                }
                if !ledger.runs[i].sessionEnded {
                    ledger.runs[i].sessionEnded = true
                    ledger.runs[i].scratchOnLowDisk = limits.cleanScratch
                }
                guard limits.cleanScratch, ledger.runs[i].scratchOnLowDisk == true else { continue }
                _ = cleanTrackedFiles(&ledger.runs[i]) { limits.belowMinimum(freeGB()) }
            }
        }
    }

    func cleanTrackedFiles(_ run: inout SimulatorRun, while permitted: () -> Bool) -> Int {
        let count = run.scratch.count
        for (name, stamp) in run.scratch {
            guard permitted() else { break }
            guard let url = try? temporary(run.id, name), stamp.removeIfUnchanged(url) else { continue }
            run.scratch[name] = nil
        }
        return count - run.scratch.count
    }

    enum Cleanup {
        case release, lowDisk, manual
    }

    /// Serialize pinning and cleanup for this run without holding up unrelated
    /// simulator requests while walking or removing a large build.
    func withBuildLock<T>(_ id: UUID, _ body: () throws -> T) throws -> T {
        try checkFolder(id)
        let path = FileStamp.physicalPath(folder(id).path(percentEncoded: false))
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw RunProblem("Cannot open the run folder.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw RunProblem("Build cleanup is in progress.") }
        return try body()
    }

    func setKeepBuild(_ id: UUID, keep: Bool) throws {
        try change { ledger in
            let i = try ledger.index(id)
            guard !ledger.runs[i].removedBuild else { throw RunProblem("Build already removed.") }
            if ledger.runs[i].released == nil {
                ledger.runs[i].keepBuild = keep
            } else {
                try withBuildLock(id) { ledger.runs[i].keepBuild = keep }
            }
        }
    }

    private func eligibleBuild(_ id: UUID, trigger: Cleanup, in ledger: RunLedger) throws -> FileStamp? {
        let run = ledger.runs[try ledger.index(id)]
        guard let stamp = run.build, !run.removedBuild, !run.keepBuild, run.released != nil,
            run.phase == .finished || run.phase == .failed
        else { throw RunProblem("This build is protected.") }
        switch trigger {
        case .release: guard ledger.limits.cleanReleased else { return nil }
        case .lowDisk:
            guard ledger.limits.cleanLowDisk, ledger.limits.belowMinimum(freeGB()) else { return nil }
        case .manual: break
        }
        return stamp
    }

    func removeBuild(_ id: UUID, trigger: Cleanup) throws {
        try withBuildLock(id) {
            guard let stamp = try eligibleBuild(id, trigger: trigger, in: read()) else { return }
            do {
                try checkFolder(id)
                guard try FileStamp.output(build(id)) == stamp else {
                    throw RunProblem("The build changed. Review it in Finder.")
                }
                guard try eligibleBuild(id, trigger: trigger, in: savedLedger()) == stamp else { return }
                try checkFolder(id)
                var rootStamp = stamp
                rootStamp.tree = nil
                guard try FileStamp(build(id)) == rootStamp else { throw RunProblem("The build folder changed.") }
                try FileManager.default.removeItem(at: build(id))
            } catch {
                try change { current in
                    let index = try current.index(id)
                    current.runs[index].reason = "Cleanup skipped. " + error.localizedDescription
                }
                throw error
            }
            try change { current in
                let index = try current.index(id)
                current.runs[index].removedBuild = true
                current.runs[index].reason = nil
            }
        }
    }

    /// A long-lived store must sample the volume again after each deletion.
    ///
    /// URL resource values can retain the first capacity reading for the life of the queue.
    func freeGB() -> Int? {
        var volume = statfs()
        guard statfs(root.path(percentEncoded: false), &volume) == 0 else { return nil }
        let bytes = volume.f_bavail * UInt64(volume.f_bsize)
        return Int(bytes / 1_000_000_000)
    }

    func relieveDisk() throws {
        let ledger = try read()
        let limits = ledger.limits
        guard limits.cleanLowDisk || limits.cleanScratch || limits.routeTemporary == true,
            limits.belowMinimum(freeGB())
        else { return }
        // Concurrent agents must not each start a different eviction for the
        // same shortage. This lock is separate from the simulator queue.
        let path = FileStamp.physicalPath(root.path(percentEncoded: false))
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw RunProblem("Cannot open the runs folder.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }
        let sessions = Result {
            if limits.cleanScratch || limits.routeTemporary == true {
                try cleanSessionFiles(manual: false)
            }
        }
        if limits.cleanLowDisk { removeOldBuilds(ledger) }
        try sessions.get()
    }

    private func removeOldBuilds(_ ledger: RunLedger) {
        let candidates = ledger.runs.filter {
            $0.released != nil && !$0.removedBuild && !$0.keepBuild && $0.build != nil
        }
        .sorted { ($0.released ?? .distantFuture) < ($1.released ?? .distantFuture) }
        for run in candidates {
            guard ledger.limits.belowMinimum(freeGB()) else { return }
            // A changed or missing build stays protected. Continue with the next eligible one.
            try? removeBuild(run.id, trigger: .lowDisk)
        }
    }
}
#endif
