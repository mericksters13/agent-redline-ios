#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct FirstReportCheckTests {
    private let temporary = TemporaryFolder("FirstReportCheckTests")
    private var root: URL { temporary.url.standardizedFileURL }
    private var paths: HubPaths { HubPaths(root: root.appending(path: "hub-root", directoryHint: .isDirectory)) }
    private var worktree: URL { root.appending(path: "Plain", directoryHint: .isDirectory) }
    private var source: String { worktree.appending(path: "Sources/App.swift").path }
    private let device = "test-device"
    private let bundleID = "com.example.plain"

    private func fixture() throws -> FirstReportCheck {
        try FileManager.default.createDirectory(at: worktree.appending(path: ".git"), withIntermediateDirectories: true)
        try Data("targets:\n  Plain:\n    settings:\n      PRODUCT_BUNDLE_IDENTIFIER: \(bundleID)\n".utf8)
            .write(to: worktree.appending(path: "project.yml"))
        let chat = HubMessage.Chat(
            id: "choice",
            agent: "codex",
            title: "Fix a button",
            folder: "Plain",
            isSameWorktree: true,
            lastActive: .now
        )
        return FirstReportCheck(
            worktree: worktree.path,
            bundleID: bundleID,
            device: device,
            chat: chat,
            startedAt: .now.addingTimeInterval(-5)
        )
    }

    private func listing(for check: FirstReportCheck) -> [String: Any] {
        [
            "app": ["sourceFile": source], "firstReportTest": true,
            "destination": ["agent": check.chat.agent, "chat": check.chat.id],
        ]
    }

    @discardableResult
    private func report(_ listing: [String: Any], device: String? = nil, date: Date = .now) throws -> URL {
        try fileInboxReport(
            "20261004-132000-\(UUID().uuidString)",
            bundleID: bundleID,
            in: paths,
            listing: listing,
            device: device ?? self.device,
            receivedAt: date
        )
    }

    @Test func macReceiptQueuedDeliveryAndCompletedClaimAreDistinct() async throws {
        let check = try fixture()
        #expect(await check.progress(in: paths) == .waiting)
        let folder = try report(listing(for: check))
        #expect(await check.progress(in: paths) == .onMac)
        try ChatDelivery.save(.init(agent: nil, chat: nil, title: "Chat closed", kind: .waiting), in: folder)
        #expect(await check.progress(in: paths) == .unavailable)
        try ChatDelivery.save(.init(agent: .codex, chat: "other", title: "Other chat", kind: .sent), in: folder)
        #expect(await check.progress(in: paths) == .onMac)
        try ChatDelivery.save(
            .init(agent: .codex, chat: check.chat.id, title: check.chat.title, kind: .nextMessage),
            in: folder
        )
        #expect(await check.progress(in: paths) == .nextMessage)
        try ChatDelivery.save(
            .init(agent: .codex, chat: check.chat.id, title: check.chat.title, kind: .sent),
            in: folder
        )
        #expect(await check.progress(in: paths) == .handedOver)

        func claim(_ chat: String, sending: Int32? = nil) throws {
            let claim = Claim(
                chat: ChatID.make(.codex, chat),
                agent: "codex",
                folder: worktree.path,
                claimedAt: .now,
                handingOverIn: sending
            )
            try HubPaths.encoder.encode(claim).write(to: folder.appending(path: Inbox.claimFile))
        }
        try claim("other")
        #expect(await check.progress(in: paths) == .onMac)
        try claim(check.chat.id, sending: getpid())
        #expect(await check.progress(in: paths) == .onMac)
        try claim(check.chat.id)
        #expect(await check.progress(in: paths) == .handedOver)
    }

    @Test func ignoresOrdinaryStaleAndInvalidReports() async throws {
        let check = try fixture()
        let valid = listing(for: check)
        try report(valid, date: check.startedAt.addingTimeInterval(-60))
        try report(valid, device: "other-device")
        var ordinary = valid
        ordinary.removeValue(forKey: "firstReportTest")
        try report(ordinary)
        var wrongProject = valid
        wrongProject["app"] = ["sourceFile": root.appending(path: "Other/App.swift").path]
        try report(wrongProject)
        var wrongChat = valid
        wrongChat["destination"] = ["agent": "codex", "chat": "other"]
        try report(wrongChat)
        let malformed = try report(valid)
        try Data("{".utf8).write(to: malformed.appending(path: "report.json"))
        #expect(await check.progress(in: paths) == .waiting)
    }

    @Test func targetExpiresAndStaleChatsDoNotGetSuggested() throws {
        var check = try fixture()
        #expect(check.matches(device: device, bundle: bundleID))
        #expect(!check.matches(device: "other", bundle: bundleID))
        #expect(!check.matches(device: device, bundle: "com.example.other"))
        let current = HubMessage.ChatList(agents: ["codex"], chats: [check.chat])
        #expect(check.suggestedChat(in: current, source: source) == check.chat.id)
        #expect(check.suggestedChat(in: current, source: nil) == nil)
        #expect(check.suggestedChat(in: current, source: root.appending(path: "Other.swift").path) == nil)
        var another = check.chat
        another.agent = "claude"
        var moved = check.chat
        moved.isSameWorktree = false
        for chats in [[], [another], [moved], [check.chat, another]] {
            let list = HubMessage.ChatList(agents: ["codex", "claude"], chats: chats)
            #expect(check.suggestedChat(in: list, source: source) == nil)
        }
        check.startedAt = .now.addingTimeInterval(-1801)
        #expect(!check.matches(device: device, bundle: bundleID))
    }

    @Test func staleTestReportNeverStartsAnotherChat() throws {
        let check = try fixture()
        let valid = listing(for: check)
        let folder = try report(valid)
        func route(_ folder: URL, _ chats: [HubMessage.Chat]) -> ReportDestination {
            Routing.destination(of: folder, bundleID: bundleID) { _, _ in
                HubMessage.ChatList(agents: ["claude", "codex"], chats: chats)
            }
        }
        var other = check.chat
        other.id = "another"
        var moved = check.chat
        moved.isSameWorktree = false
        #expect(route(folder, [other, check.chat]) == .chat(.codex, id: check.chat.id))
        for chats in [[], [other], [moved]] {
            guard case .undecided = route(folder, chats) else {
                Issue.record("An unavailable test chat must leave its report on the Mac.")
                continue
            }
        }
        var invalid = valid
        invalid.removeValue(forKey: "destination")
        guard case .undecided = route(try report(invalid), [check.chat]) else {
            Issue.record("A test report without a destination must stay on the Mac.")
            return
        }
    }

    @Test func writingThePhoneAddressDoesNotConfirmTheAppCanPreview() throws {
        let check = try fixture()
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        try Data().write(to: paths.root.appending(path: "local-only"))
        let hub = Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")),
            apps: [bundleID],
            claudeChats: { [] }
        )
        hub.setFirstReport(check)
        var address = HubMessage.Address(device: device, hosts: [], port: 0, token: nil, firstReportChatID: "other")
        hub.installed(address, for: bundleID)
        #expect(hub.reportConnection(check) == .connecting)
        address.firstReportChatID = check.chat.id
        hub.installed(address, for: bundleID)
        #expect(hub.reportConnection(check) == .addressWritten)
        hub.setFirstReport(nil)
        #expect(hub.reportConnection(check) == .connecting)
    }

    @Test func localOnlyStaysOnUntilExplicitPhoneSetup() throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        let marker = paths.root.appending(path: "local-only")
        try Data().write(to: marker)
        let hub = Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/true")),
            apps: [bundleID],
            claudeChats: {
                Issue.record("Local setup must not poll open Claude chats.")
                return []
            }
        )
        hub.updateApps(isStarting: true)
        #expect(hub.localOnly)
        #expect(hub.apps == [bundleID])
        try hub.enablePhoneReports()
        #expect(!hub.localOnly)
        try hub.enablePhoneReports()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
#endif
