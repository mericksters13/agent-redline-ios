#if os(macOS)
import Darwin
import Foundation

extension Inbox {
    /// Freeze the selection before confirmation.
    ///
    /// New arrivals and replacement folders stay put.
    struct Removal: Equatable, Sendable {
        let folder: URL
        let receivedAt: Date
        let inode: ino_t
        let volume: dev_t

        private static func directory(_ url: URL) -> stat? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return info
        }

        init?(_ url: URL, paths: HubPaths) {
            let app = url.deletingLastPathComponent()
            guard app.deletingLastPathComponent().standardizedFileURL == paths.inbox.standardizedFileURL,
                !app.lastPathComponent.hasPrefix("."), !url.lastPathComponent.hasPrefix("."),
                Self.directory(paths.inbox) != nil, Self.directory(app) != nil,
                let info = Self.directory(url),
                let data = try? StoredFile.read(url.appending(path: sourceFile)),
                let source = try? HubPaths.decoder.decode(ReportSource.self, from: data),
                source.bundleID == app.lastPathComponent,
                Inbox.folderName(reportID: source.reportID, device: source.device) == url.lastPathComponent
            else { return nil }

            // A completed claim supersedes an earlier wait. An incomplete or unreadable claim never does.
            do {
                if let data = try StoredFile.read(url.appending(path: claimFile)) {
                    let claim = try HubPaths.decoder.decode(Claim.self, from: data)
                    guard claim.handingOverIn == nil else { return nil }
                } else {
                    guard let delivery = ChatDelivery.load(from: url), !delivery.isPending else { return nil }
                }
            } catch { return nil }
            folder = url
            receivedAt = source.receivedAt
            inode = info.st_ino
            volume = info.st_dev
        }
    }

    static func deliveredReports(in paths: HubPaths, before cutoff: Date?) -> [Removal] {
        reports(for: nil, paths: paths).compactMap { report in
            guard report.source.receivedAt < (cutoff ?? .distantFuture) else { return nil }
            return Removal(report.folder, paths: paths)
        }
    }

    /// Move the local copy only.
    ///
    /// If Trash is unavailable there is no permanent deletion fallback.
    static func moveToTrash(
        _ selection: [Removal],
        paths: HubPaths,
        move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> Set<URL> {
        var moved = Set<URL>()
        for report in selection {
            guard Removal(report.folder, paths: paths) == report else { continue }
            do {
                try withClaimLock(report.folder) {
                    guard Removal(report.folder, paths: paths) == report else { return }
                    try move(report.folder)
                    moved.insert(report.folder)
                }
            } catch { continue }
        }
        return moved
    }
}
#endif
