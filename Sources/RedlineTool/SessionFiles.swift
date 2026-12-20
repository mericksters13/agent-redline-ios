#if os(macOS)
import Darwin
import Foundation

/// Recheck location ownership at confirmation.
struct SessionLocation: Equatable {
    enum Kind: String, CaseIterable {
        case exports = "Mac exports"
        case simulator = "Simulator"
        case output = "Tool output"
        case temporary = "Temporary files"
        case build = "Build files"
    }

    let kind: Kind
    let path: String
    let device: Int32
    let inode: UInt64
    let directory: Bool
    let run: UUID?
    let readOnly: String?
    let since: TimeInterval?
    let released: Date?

    init?(
        _ url: URL,
        kind: Kind,
        owner: FileStamp? = nil,
        run: UUID? = nil,
        readOnly: String? = nil,
        since: TimeInterval? = nil,
        released: Date? = nil
    ) {
        let path = FileStamp.physicalPath(url.path)
        guard let stamp = try? FileStamp(url), stamp.isDirectory || owner != nil,
            owner == nil
                || (stamp.device == owner?.device && stamp.inode == owner?.inode
                    && stamp.isDirectory == owner?.isDirectory)
        else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        close(fd)
        self.kind = kind
        self.path = path
        device = stamp.device
        inode = stamp.inode
        directory = stamp.isDirectory
        self.run = run
        self.readOnly = kind == .output ? Self.outputProtection(url) : readOnly
        self.since = since
        self.released = released
    }

    /// A retained build can have new files or a replacement folder after release.
    func includes(_ info: stat) -> Bool {
        let born = info.st_birthtimespec
        let created = Double(born.tv_sec) + Double(born.tv_nsec) / 1_000_000_000
        if let since, created < since { return false }
        // The ledger saves release times with millisecond precision.
        if let released, created >= released.timeIntervalSince1970 + 0.001 { return false }
        return true
    }

    /// A tool can report a file or folder below a protected root that the scan never visits.
    private static func outputProtection(_ url: URL) -> String? {
        if url.pathComponents.contains(where: { $0.lowercased() == "sourcepackages" }) { return "Package sources" }
        var parent = url.deletingLastPathComponent()
        while !parent.path.isEmpty && parent.path != "/" {
            var info = stat()
            if lstat(parent.appending(component: ".git").path, &info) == 0 { return "Git checkout" }
            guard errno == ENOENT else { return "Unverified folder" }
            if lstat(parent.appending(component: "report.json").path, &info) == 0 { return "Saved report" }
            guard errno == ENOENT else { return "Unverified folder" }
            parent.deleteLastPathComponent()
        }
        return nil
    }
}

struct SessionFile: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let location: SessionLocation
    let stamp: FileStamp
    let bytes: Int64
    let protection: String?
}

struct SessionFiles: Identifiable {
    let id: UUID
    let title: String
    let subtitle: String
    let active: Bool
    var files: [SessionFile] = []
    var fileCount = 0
    var bytes: Int64 = 0
    var incomplete = false
    var disconnected = false

    /// Directory walks run off the UI thread and outside the reservation lock.
    mutating func scan(
        _ locations: [SessionLocation],
        excluding otherOutputs: [Int32: Set<UInt64>],
        summariesOnly: Bool
    ) throws {
        for location in locations {
            try Task.checkCancellation()
            let root = location.path
            let excluded = otherOutputs[location.device] ?? []
            if excluded.contains(location.inode) { continue }
            if !location.directory {
                var info = stat()
                guard lstat(root, &info) == 0, info.st_ino == location.inode else {
                    incomplete = true
                    continue
                }
                record(root, in: location, info: info, protection: location.readOnly, summariesOnly: summariesOnly)
                continue
            }
            var pending = [(root, location.readOnly)]
            while let (folder, protection) = pending.popLast() {
                try Task.checkCancellation()
                let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard descriptor >= 0 else {
                    incomplete = true
                    continue
                }
                guard let directory = fdopendir(descriptor) else {
                    close(descriptor)
                    incomplete = true
                    continue
                }
                defer { closedir(directory) }
                var current = stat()
                guard fstat(descriptor, &current) == 0, current.st_dev == location.device,
                    folder != root || current.st_ino == location.inode
                else {
                    incomplete = true
                    continue
                }
                if location.released != nil && !location.includes(current) { continue }
                var protected = protection
                var marker = stat()
                if fstatat(descriptor, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 {
                    protected = "Git checkout"
                } else if fstatat(descriptor, "report.json", &marker, AT_SYMLINK_NOFOLLOW) == 0 {
                    protected = "Saved report"
                }
                while let item = readdir(directory) {
                    try Task.checkCancellation()
                    guard
                        let name = withUnsafeBytes(
                            of: &item.pointee.d_name,
                            { buffer in
                                buffer.baseAddress.flatMap {
                                    String(validatingCString: $0.assumingMemoryBound(to: CChar.self))
                                }
                            }
                        ), !name.hasPrefix(".")
                    else { continue }
                    var info = stat()
                    guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        incomplete = true
                        continue
                    }
                    guard info.st_dev == location.device, !excluded.contains(info.st_ino) else { continue }
                    let path = folder + "/" + name
                    if info.st_mode & S_IFMT == S_IFDIR {
                        let reason = name == "SourcePackages" ? "Package sources" : protected
                        pending.append((path, reason))
                    } else {
                        record(path, in: location, info: info, protection: protected, summariesOnly: summariesOnly)
                    }
                }
            }
        }
        files.sort { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes }
    }

    private mutating func record(
        _ path: String,
        in location: SessionLocation,
        info: stat,
        protection: String?,
        summariesOnly: Bool
    ) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_dev == location.device,
            let stamp = try? FileStamp(info)
        else { return }
        guard location.includes(info) else { return }
        let allocated = Int64(info.st_blocks) * 512
        bytes += allocated
        fileCount += 1
        guard !summariesOnly else { return }
        let reason = path.hasSuffix("/report.json") ? "Saved report" : protection
        files.append(SessionFile(path: path, location: location, stamp: stamp, bytes: allocated, protection: reason))
    }
}
#endif
