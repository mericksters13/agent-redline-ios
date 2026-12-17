#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct ReportRemovalTests {
    let root = TemporaryFolder("ReportRemoval")
    private var paths: HubPaths { HubPaths(root: root.url) }

    private func report(_ number: Int, days: Int = 20, delivered: Bool = true) throws -> URL {
        let name = String(format: "20261004-%06d-00000001", number)
        let url = try fileInboxReport(
            name,
            in: paths,
            listing: [:],
            receivedAt: Date.now.addingTimeInterval(-Double(days) * 86400)
        )
        if delivered {
            try ChatDelivery.save(.init(agent: .claude, chat: "chat", title: "Example", kind: .sent), in: url)
        }
        return url
    }

    @Test func bulkIncludesOlderPagesAndFreezesTheConfirmedSet() throws {
        for number in 1...35 { _ = try report(number) }
        let recent = try report(36, days: 2)
        let waiting = try report(37, delivered: false)
        let selection = Inbox.deliveredReports(in: paths, before: Date.now.addingTimeInterval(-7 * 86400))
        #expect(selection.count == 35)
        let late = try report(38)
        let moved = Inbox.moveToTrash(selection, paths: paths) { url in
            try FileManager.default.moveItem(at: url, to: root.url.appending(path: url.lastPathComponent))
        }
        #expect(moved.count == 35)
        let remaining = Set(HubWindowModel.readReports(paths: paths).rows.map(\.folder))
        #expect(remaining == [waiting, recent, late])
        #expect(Inbox.deliveredReports(in: paths, before: nil).count == 2)
    }

    @Test func neverMovesActiveOrMalformedClaimsOrPendingDeliveries() throws {
        let folder = try report(1)
        let claim = folder.appending(path: Inbox.claimFile)
        let candidate = try #require(Inbox.Removal(folder, paths: paths))
        var handoff = Claim(chat: "chat", agent: "codex", folder: "project", claimedAt: .now, handingOverIn: getpid())
        try HubPaths.encoder.encode(handoff).write(to: claim)
        #expect(Inbox.moveToTrash([candidate], paths: paths) { _ in Issue.record("Still handing over") }.isEmpty)
        try Data("invalid".utf8).write(to: claim)
        #expect(Inbox.Removal(folder, paths: paths) == nil)
        try FileManager.default.removeItem(at: claim)
        try ChatDelivery.save(.init(agent: .codex, chat: "chat", title: "Waiting", kind: .nextMessage), in: folder)
        #expect(Inbox.Removal(folder, paths: paths) == nil)
        handoff.handingOverIn = nil
        try HubPaths.encoder.encode(handoff).write(to: claim)
        #expect(Inbox.Removal(folder, paths: paths) != nil)
    }

    @Test func replacementsLinksAndFailedMovesKeepTheOriginalData() throws {
        let folder = try report(1)
        let candidate = try #require(Inbox.Removal(folder, paths: paths))
        let failed = Inbox.moveToTrash([candidate], paths: paths) { _ in throw CocoaError(.fileWriteNoPermission) }
        #expect(failed.isEmpty)
        let other = root.url.appending(path: "saved")
        try FileManager.default.moveItem(at: folder, to: other)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: other)
        #expect(Inbox.Removal(folder, paths: paths) == nil)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.copyItem(at: other, to: folder)
        #expect(Inbox.moveToTrash([candidate], paths: paths) { _ in Issue.record("Replacement") }.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "screen-1.jpg").path))
        #expect(Inbox.Removal(folder, paths: HubPaths(root: other)) == nil)
    }
}
#endif
