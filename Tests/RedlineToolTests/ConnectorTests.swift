#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct ConnectorTests {
    let folder = TemporaryFolder("ConnectionHealth")
    private var file: URL { folder.url.appending(component: "hooks.json") }
    private var store: RunStore { RunStore(HubPaths(root: folder.url)) }

    @Test(arguments: Agent.allCases)
    func installationAndActivityAreDifferent(_ agent: Agent) throws {
        try store.setTracking(agent, executable: "/usr/bin/true", file: file)
        var link = try #require(store.activeSessions().links[agent.rawValue])
        #expect(ConnectionHealth.installation(link, agent: agent, file: file) == nil)
        link.verified = true
        #expect(ConnectionHealth.activity(link) == .waiting(SessionLink.events))
        for name in SessionLink.events.dropLast() { link.record(name) }
        #expect(ConnectionHealth.activity(link) == .waiting(["SessionEnd"]))
        link.record("SessionEnd")
        #expect(ConnectionHealth.activity(link) == .ready)

        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var hooks = try #require(json["hooks"] as? [String: Any])
        hooks["PreToolUse"] = nil
        json["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(ConnectionHealth.installation(link, agent: agent, file: file) == .repair(["PreToolUse"]))
        json["disableAllHooks"] = true
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(ConnectionHealth.installation(link, agent: agent, file: file) == .disabled)
        try Data("{".utf8).write(to: file)
        #expect(ConnectionHealth.installation(link, agent: agent, file: file) == .unreadable)
    }

    @Test func reportDeliveryCannotVerifySessionHooks() throws {
        let link = SessionLink(executable: "/usr/bin/true")
        var hooks = SessionLink.installedEvents(.codex).map { name -> [String: Any] in
            let row: [String: Any] = [
                "source": "user", "enabled": true, "command": link.command(.codex),
                "eventName": name.prefix(1).lowercased() + name.dropFirst(), "trustStatus": "trusted",
            ]
            return row
        }
        #expect(CodexHookCheck.trust(hooks, link: link) == nil)
        hooks[1]["trustStatus"] = "untrusted"
        hooks[2]["trustStatus"] = "modified"
        #expect(CodexHookCheck.trust(hooks, link: link) == .review(["PreToolUse", "PostToolUse"]))
        hooks[2]["enabled"] = false
        #expect(CodexHookCheck.trust(hooks, link: link) == .inactive(["PostToolUse"]))
        hooks[0]["command"] = "Report delivery"
        #expect(CodexHookCheck.trust(hooks, link: link) == .unavailable)
    }

    private func response(_ text: String, failed: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tool_response": ["content": [["type": "text", "text": text]], "isError": failed] as [String: Any]
        ])
    }

    @Test func onlyConfirmedDefaultsAreUsed() throws {
        let id = UUID()
        let json = "{\n  \"simulatorId\": \"\(id.uuidString)\"\n}"
        let use = "Active defaults profile: profile\nKnown profiles: profile\nCurrent defaults: \(json)\nNotices:"
        let select = "Defaults updated:\n\(json)\nNotices:"
        let prefix = SimulatorIntent.xcode
        #expect(try XcodeDefaults.device(in: response(select), tool: prefix + "session_set_defaults") == id)
        #expect(try XcodeDefaults.device(in: response(use), tool: prefix + "session_use_defaults_profile") == id)
        #expect(try XcodeDefaults.device(in: response(json), tool: prefix + "session_show_defaults") == id)
        #expect(try XcodeDefaults.device(in: response(json), tool: prefix + "session_clear_defaults") == nil)
        #expect(
            try XcodeDefaults.device(in: response(json, failed: true), tool: prefix + "session_show_defaults") == nil
        )
        #expect(
            try XcodeDefaults.device(in: response("Warning: \(json)"), tool: prefix + "session_show_defaults") == nil
        )
    }

    @Test func profileSwitchAndLaunchAreScopedToTheSession() throws {
        try store.setTracking(.codex, executable: "/usr/bin/true", file: file)
        let id = try #require(store.activeSessions().links["codex"]?.id)
        for session in ["one", "two"] {
            try store.receive(
                SessionEvent(sessionID: session, hookEventName: "SessionStart", cwd: folder.url.path),
                agent: .codex,
                connection: id
            )
        }
        let first = UUID()
        let second = UUID()
        func tool(_ name: String, _ call: String, _ value: UUID) throws {
            let event = SessionEvent(
                sessionID: "one",
                hookEventName: name,
                toolName: SimulatorIntent.xcode + "session_show_defaults",
                toolUseID: call
            )
            let data = try response("{\"simulatorId\":\"\(value)\",\"env\":{\"PRIVATE\":\"not persisted\"}}")
            try store.recordDefaults(event, input: data, agent: .codex, link: id)
        }
        func selected(_ key: String = "one") throws -> UUID? {
            try store.activeSessions().sessions.first { $0.key == key }?.xcodeDevice
        }
        try tool("PreToolUse", "a", first)
        try tool("PostToolUse", "a", first)
        #expect(try selected() == first)
        #expect(try selected("two") == nil)
        let log = try store.activeSessions()
        let link = try #require(log.links["codex"])
        #expect(ConnectionHealth.activity(link) == .waiting(["UserPromptSubmit", "Stop", "SessionEnd"]))
        #expect(!String(decoding: try JSONEncoder().encode(log), as: UTF8.self).contains("PRIVATE"))
        try tool("PreToolUse", "b", second)
        #expect(try selected() == nil)
        try tool("PostToolUse", "wrong", second)
        #expect(try selected() == nil)
        try tool("PreToolUse", "c", second)
        try tool("PostToolUse", "c", second)
        #expect(try selected() == second)
        let boot = SessionEvent(
            sessionID: "one",
            hookEventName: "PreToolUse",
            toolName: SimulatorIntent.xcode + "boot_sim"
        )
        #expect(SimulatorIntent.parse(boot) == .boot(nil))
        let reply = try store.simulatorReply(.boot(nil), event: boot, agent: .codex, link: id)
        #expect(String(decoding: reply, as: UTF8.self).contains("No matching Redline simulator"))
        #expect(try store.read().runs.isEmpty)
    }
    @Test func claudeFailureDoesNotSaveMessagesOrEndTheSession() throws {
        try store.setTracking(.claude, executable: "/usr/bin/true", file: file)
        let id = try #require(store.activeSessions().links["claude"]?.id)
        try store.receive(
            SessionEvent(sessionID: "one", hookEventName: "SessionStart", cwd: folder.url.path),
            agent: .claude,
            connection: id
        )
        let json =
            #"{"session_id":"one","hook_event_name":"StopFailure","error":"billing_error","error_details":"sensitive","last_assistant_message":"private"}"#
        let event = try JSONDecoder().decode(SessionEvent.self, from: Data(json.utf8))
        try store.receive(event, agent: .claude, connection: id)
        let log = try store.activeSessions()
        let link = try #require(log.links["claude"])
        #expect(ConnectionHealth.activity(link) == .failed(.billing))
        let saved = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        #expect(!saved.contains("sensitive") && !saved.contains("private"))
        #expect(log.sessions.first?.ended == false)
        try store.receive(SessionEvent(sessionID: "one", hookEventName: "Stop"), agent: .claude, connection: id)
        #expect(try store.activeSessions().links["claude"]?.lastFailure == nil)
        #expect(SessionLink.installedEvents(.codex).contains("SubagentStart"))
    }

    @Test func invalidSettingsAndMissingProgramsAreNotHealthy() throws {
        let link = SessionLink(executable: folder.url.appending(component: "missing").path)
        #expect(ConnectionHealth.installation(link, agent: .codex, file: file) == .missingExecutable)
        let path = URL(filePath: "/usr/bin/true")
        let valid = SessionLink(executable: path.path)
        #expect(
            ConnectionHealth.installation(valid, agent: .codex, file: file)
                == .repair(SessionLink.installedEvents(.codex))
        )
        #expect(CodexHookCheck.trust([], link: valid) == .unavailable)
    }

    @Test func upgradedConnectionsRetainTheSameOwner() throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        for agent in Agent.allCases {
            let link = SessionLink(executable: "/usr/bin/true")
            var hooks = [String: Any]()
            for event in SessionLink.originalEvents {
                var group = SessionLink.group(event, command: link.command(agent))
                if event == "PreToolUse" {
                    group["matcher"] = "^(Bash|Write|Edit|MultiEdit|apply_patch|" + SimulatorIntent.previousTools + ")$"
                } else if event == "PostToolUse" {
                    group["matcher"] = SessionLink.baseMatcher
                }
                hooks[event] = [group]
            }
            try JSONSerialization.data(withJSONObject: ["hooks": hooks]).write(to: file)
            try link.upgradeSimulatorMatcher(agent, file: file)
            #expect(link.installed(agent, in: file))
            let first = try Data(contentsOf: file)
            try link.upgradeSimulatorMatcher(agent, file: file)
            #expect(try Data(contentsOf: file) == first)
        }
    }

}
#endif
