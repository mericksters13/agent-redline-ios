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

    init?(
        _ url: URL,
        kind: Kind,
        owner: FileStamp? = nil,
        run: UUID? = nil,
        readOnly: String? = nil,
        since: TimeInterval? = nil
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
        self.readOnly = readOnly
        self.since = since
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
    mutating func scan(_ locations: [SessionLocation], excluding otherOutputs: Set<String>, summariesOnly: Bool) throws
    {
        for location in locations {
            try Task.checkCancellation()
            let root = location.path
            if otherOutputs.contains(root) { continue }
            if !location.directory {
                var info = stat()
                if lstat(root, &info) == 0 {
                    record(root, in: location, info: info, protection: location.readOnly, summariesOnly: summariesOnly)
                }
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
                    guard info.st_dev == location.device else { continue }
                    let path = folder + "/" + name
                    if otherOutputs.contains(path) { continue }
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
        if let since = location.since {
            let born = info.st_birthtimespec
            if Double(born.tv_sec) + Double(born.tv_nsec) / 1_000_000_000 < since { return }
        }
        let allocated = Int64(info.st_blocks) * 512
        bytes += allocated
        fileCount += 1
        guard !summariesOnly else { return }
        let reason = path.hasSuffix("/report.json") ? "Saved report" : protection
        files.append(SessionFile(path: path, location: location, stamp: stamp, bytes: allocated, protection: reason))
    }
}
#endif
