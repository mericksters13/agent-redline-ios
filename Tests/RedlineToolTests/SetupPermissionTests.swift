#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct SetupPermissionTests {
    private let folder = TemporaryFolder("SetupPermissions")
    private var store: RunStore { RunStore(HubPaths(root: folder.url)) }
    private var profile: URL { folder.url.appending(path: "profile", directoryHint: .isDirectory) }
    private var file: URL { profile.appending(path: "settings.json") }
    private var defaultFile: URL { folder.url.appending(path: "default.json") }
    private let command = "/usr/bin/true"

    private func connectProfile() throws -> SessionLink {
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data(#"{"theme":"dark"}"#.utf8).write(to: file)
        try store.setTracking(.claude, executable: command, file: defaultFile, claudeFolder: profile.path)
        return try #require(store.activeSessions().links["claude"])
    }

    private func turn(_ link: SessionLink) throws {
        for name in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"] {
            let event = SessionEvent(
                sessionID: "first",
                hookEventName: name,
                cwd: folder.url.path,
                toolName: "Bash",
                toolUseID: "one",
                backgroundTasks: []
            )
            try store.receive(event, agent: .claude, connection: link.id)
        }
    }

    @Test func accessOnlyChecksSignInForTheSelectedProfile() async throws {
        let claude = try connectProfile()
        let command = folder.url.appending(path: "status")
        let check = """
            #!/bin/sh
            case "$*" in
                "auth status") test "$CLAUDE_CONFIG_DIR" = "$0.profile" ;;
                "login status") exit 0 ;;
                *) exit 1 ;;
            esac
            """
        try Data(check.utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        var selected = claude
        selected.claudeFolder = command.path + ".profile"
        let custom = selected
        let codex = SessionLink(executable: "/usr/bin/true")
        let result = await offPool {
            [
                HubWindowModel.sessionCommand(.claude, link: custom, command: command),
                HubWindowModel.sessionCommand(.claude, link: claude, command: command),
                HubWindowModel.sessionCommand(.codex, link: codex, command: command),
                HubWindowModel.sessionCommand(.codex, link: codex, command: nil),
                HubWindowModel.sessionCommand(.codex, link: codex, command: URL(filePath: "/usr/bin/false")),
            ].map(\.health)
        }
        #expect(result == [.working, .broken, .working, .broken, .broken])
    }

    @Test @MainActor func partialApprovalNeverFinishesSetup() throws {
        let model = RunModel(store: store)
        #expect(!model.permissionsReady)
        var link = SessionLink(executable: command)
        link.received = Set(SessionLink.originalEvents)
        model.sessionLog.links["claude"] = link
        #expect(!model.permissionsReady)
        link.received = Set(SessionLink.events)
        model.sessionLog.links["claude"] = link
        #expect(model.permissionsReady)
        model.sessionLog.links["codex"] = SessionLink(executable: command, received: link.received)
        #expect(!model.permissionsReady)
        for issue in [
            ConnectionHealth.review(["Stop"]), .inactive(["Stop"]), .unavailable, .disabled, .repair(["Stop"]),
        ] {
            model.hookIssues[.codex] = issue
            #expect(!model.permissionsReady)
        }
        model.sessionLog.links["codex"] = nil
        model.sessionLog.links["claude"]?.lastFailure = .account
        #expect(!model.permissionsReady)
    }

    @Test func selectedProfileRequiresActivityAndSurvivesRelaunch() async throws {
        let link = try connectProfile()
        #expect(link.settingsFile(for: .claude).path == file.path)
        #expect(!FileManager.default.fileExists(atPath: defaultFile.path))
        let device = ManagedSimulator(
            id: UUID(),
            name: "Redline test",
            profile: .init(type: "iPhone-17-Pro", runtime: "iOS-27-0")
        )
        try store.change { $0.devices.append(device) }
        try await store.pauseSetup()
        await #expect(throws: RunProblem.self) {
            try await store.completeSetup(links: ["claude": link], device: device)
        }
        try turn(link)
        let links = try store.activeSessions().links
        let verified = try #require(links["claude"])
        #expect(ConnectionHealth.activity(verified) == .waiting(["SessionEnd"]))
        let original = try Data(contentsOf: file)
        try store.setTracking(.claude, executable: command, file: defaultFile)
        #expect(try Data(contentsOf: file) == original)
        #expect(try store.activeSessions().links == links)
        try await store.completeSetup(links: links, device: device)
        let reopened = try store.read()
        #expect(reopened.setupDismissed == true && reopened.setupPending == nil)
        #expect(!store.needsWelcome(reopened))
        #expect(try store.activeSessions().sessions.first?.ended == false)
        try store.setTracking(.claude, executable: nil, file: defaultFile)
        #expect(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String] == ["theme": "dark"]
        )
        #expect(!FileManager.default.fileExists(atPath: defaultFile.path))
    }

    @Test func revocationBetweenChecksAndCompletionWins() async throws {
        let link = try connectProfile()
        try turn(link)
        let device = ManagedSimulator(
            id: UUID(),
            name: "Redline test",
            profile: .init(type: "iPhone-17-Pro", runtime: "iOS-27-0")
        )
        try store.change { $0.devices.append(device) }
        let links = try store.activeSessions().links
        try Data(#"{"disableAllHooks":true}"#.utf8).write(to: file)
        await #expect(throws: RunProblem.self) {
            try await store.completeSetup(links: links, device: device)
        }
        try store.setTracking(.claude, executable: nil, file: defaultFile)
        await #expect(throws: RunProblem.self) {
            try await store.completeSetup(links: links, device: device)
        }
        #expect(try store.read().setupDismissed == nil)
    }

    @Test func profileSwitchRequiresDisconnectAndFreshActivity() throws {
        let link = try connectProfile()
        try turn(link)
        let original = try Data(contentsOf: file)
        let other = folder.url.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let otherFile = other.appending(path: "settings.json")
        try Data("{}".utf8).write(to: otherFile)
        #expect(throws: RunProblem.self) {
            try store.setTracking(.claude, executable: command, file: defaultFile, claudeFolder: other.path)
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(try Data(contentsOf: otherFile) == Data("{}".utf8))
        try store.setTracking(.claude, executable: nil, file: defaultFile)
        try store.setTracking(.claude, executable: command, file: defaultFile, claudeFolder: other.path)
        try turn(link)
        let fresh = try #require(store.activeSessions().links["claude"])
        #expect(fresh.id != link.id)
        #expect(!ConnectionHealth.activity(fresh).permitsSetup)
        #expect(fresh.installed(.claude, in: otherFile))
    }

    @Test func wrongProfileAndSymlinksStayUntouched() throws {
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        #expect(throws: RunProblem.self) {
            try store.setTracking(.claude, executable: command, file: defaultFile, claudeFolder: profile.path)
        }
        try Data("{}".utf8).write(to: defaultFile)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: defaultFile)
        #expect(!SessionLink.isClaudeProfile(profile))
        #expect(throws: RunProblem.self) {
            try store.setTracking(.claude, executable: command, file: defaultFile, claudeFolder: profile.path)
        }
        #expect(try Data(contentsOf: defaultFile) == Data("{}".utf8))
        #expect(try store.activeSessions().links.isEmpty)
    }

    @Test func repeatSetupKeepsApprovedCommandsAndNeighborOrder() throws {
        try store.setTracking(.codex, executable: command, file: defaultFile)
        let link = try #require(store.activeSessions().links["codex"])
        var settings = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: defaultFile)) as? [String: Any])
        var hooks = try #require(settings["hooks"] as? [String: [[String: Any]]])
        hooks["PreToolUse"]?.append(SessionLink.group("PreToolUse", command: "/usr/bin/false"))
        let before = try #require(hooks["PreToolUse"])
        settings["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: settings).write(to: defaultFile)
        try store.setTracking(.codex, executable: command, file: defaultFile)
        let existing = try #require(store.activeSessions().links["codex"])
        #expect(existing.command(.codex) == link.command(.codex))
        #expect(existing.installed(.codex, in: defaultFile))
        let changed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: defaultFile)) as? [String: Any])
        let updated = try #require(changed["hooks"] as? [String: [[String: Any]]])
        let after = try #require(updated["PreToolUse"])
        #expect(NSArray(array: before).isEqual(to: after))
    }
}
#endif
