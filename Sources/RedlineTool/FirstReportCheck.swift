#if os(macOS)
import Foundation

/// Only the selected installation may offer the one-time test note.
struct FirstReportCheck: Equatable, Sendable {
    let worktree: String
    let bundleID: String
    let device: String
    let chat: HubMessage.Chat
    var startedAt = Date.now

    enum Connection: Equatable {
        case connecting, addressWritten, previewRequested
    }

    enum Progress: Equatable {
        case waiting, onMac, nextMessage, unavailable, handedOver
    }

    func matches(device: String, bundle: String) -> Bool {
        self.device == device && bundleID == bundle && Date.now.timeIntervalSince(startedAt) < 1800
    }

    func suggestedChat(in list: HubMessage.ChatList, source: String?) -> String? {
        guard let source, Worktree.root(of: source) == worktree else { return nil }
        let found = list.chats.filter { $0.id == chat.id }
        guard found.count == 1, let current = found.first,
            current.agent == chat.agent, current.isSameWorktree
        else { return nil }
        return chat.id
    }

    @concurrent func progress(in paths: HubPaths) async -> Progress {
        for report in Inbox.reports(for: [bundleID], paths: paths).reversed() {
            guard report.source.receivedAt >= startedAt, report.source.device == device,
                report.source.bundleID == bundleID, let listing = ReportListing.load(from: report.folder),
                listing.firstReportTest == true, listing.app?.sourceFile.map(Worktree.root(of:)) == worktree,
                listing.destination?.agent == chat.agent, listing.destination?.chat == chat.id
            else { continue }
            if let claim = report.claim {
                guard let agent = Agent(rawValue: chat.agent), claim.agent == chat.agent,
                    claim.chat == ChatID.make(agent, chat.id), claim.handingOverIn == nil
                else { return .onMac }
                return .handedOver
            }
            guard let delivery = ChatDelivery.load(from: report.folder) else { return .onMac }
            if delivery.kind == .waiting { return .unavailable }
            guard delivery.agent == chat.agent,
                delivery.chat == chat.id
            else { return .onMac }
            if delivery.kind == .nextMessage { return .nextMessage }
            return delivery.kind == .sent ? .handedOver : .onMac
        }
        return .waiting
    }

    @concurrent static func choices(for app: SetupProject, paths: HubPaths) async -> [HubMessage.Chat] {
        ChatDirectory.list(bundleID: app.bundleID, sourceFile: app.appProject.path, paths: paths)
            .chats.filter(\.isSameWorktree)
    }

    @concurrent static func register(_ app: SetupProject, chat: HubMessage.Chat, hub: Hub, phone: Bool) async throws {
        guard Hub.isSafeName(app.bundleID), let agent = Agent(rawValue: chat.agent),
            await choices(for: app, paths: hub.paths).contains(where: { $0.id == chat.id && $0.agent == chat.agent })
        else { throw RunProblem("This chat changed. Choose a chat in this project.") }
        let record = ChatRecord(
            id: ChatID.make(agent, chat.id),
            agent: chat.agent,
            folder: app.reportWorktree,
            bundleIDs: [app.bundleID],
            pid: getpid(),
            registeredAt: .now,
            lastActiveAt: .now
        )
        try ProjectHistory.note(record, paths: hub.paths)
        if phone { try hub.enablePhoneReports() }
        hub.updateApps(isStarting: false)
        hub.refreshReportDevices()
    }

    @concurrent static func enableCodexDelivery() async throws {
        let executable = AgentSettings.homeDirectory().appending(path: ".local/bin/redline").path
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw RunProblem("Install the Redline command before enabling delivery on the next message.")
        }
        let file = AgentSettings.fileURL(for: .codex)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: file.deletingLastPathComponent().path)) == nil
        else { throw RunProblem("Review the link to the Codex settings file first.") }
        try AgentSettings.update(file) { settings in
            guard settings["disableAllHooks"] as? Bool != true,
                settings["hooks"] == nil || settings["hooks"] is [String: Any]
            else {
                throw RunProblem("Check your Codex hook settings first.")
            }
            return AgentSettings.adding(.codex, to: settings, executable: executable)
        }
    }
}
#endif
