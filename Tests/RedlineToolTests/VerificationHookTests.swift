#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct VerificationHookTests {
    private let root = TemporaryFolder("VerificationHook")
    private var store: RunStore { RunStore(HubPaths(root: root.url)) }
    private var settings: URL { root.url.appending(component: "settings.json") }

    private func tool(_ command: String, child: String? = nil) -> SessionEvent {
        SessionEvent(
            sessionID: "chat",
            hookEventName: "PreToolUse",
            cwd: root.url.path,
            toolName: "Bash",
            toolUseID: "call",
            toolInput: .init(command: command),
            agentID: child
        )
    }

    private func connect(_ agent: Agent) throws -> UUID {
        try store.setTracking(agent, executable: "/usr/bin/true", file: settings)
        return try #require(store.activeSessions().links[agent.rawValue]?.id)
    }

    private func start(_ agent: Agent, link: UUID, child: String? = nil) throws -> Data {
        let event = SessionEvent(
            sessionID: "chat",
            hookEventName: child == nil ? "SessionStart" : "SubagentStart",
            cwd: root.url.path,
            agentID: child
        )
        return try #require(
            try store.verificationReply(event, agent: agent, link: link, input: Data(), settings: settings)
        )
    }

    private func output(_ data: Data) throws -> [String: Any] {
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(json["hookSpecificOutput"] as? [String: Any])
    }

    @Test func foregroundCommandsPreserveArgumentsAndStripInlineLimits() {
        for command in [
            "simless test AppTests/Feed AppTests/Profile",
            "simless up --no-tests --json",
            "simless reload View.swift --render Feed",
            "simless act Feed tap Back",
            "simless render Feed --png /tmp/screen.png",
            "simless down",
        ] {
            #expect(VerificationHook.parse(tool(command)) == .route(command))
            let prefixed = "SIMLESS_DISK_LIMIT_GB=140 SIMLESS_HOST_IDLE_MINUTES=90 " + command
            #expect(VerificationHook.parse(tool(prefixed, child: "subagent")) == .route(command))
        }
    }

    @Test func routesPortableXcodeTestsWithAllSelectors() {
        let selection = "-only-testing:AppTests/Feed -only-testing:AppTests/Profile/testSave"
        let destination = "-destination 'platform=iOS Simulator'"
        let project = "-project App.xcodeproj -scheme App"
        let expected =
            "test AppTests/Feed AppTests/Profile/testSave --project App.xcodeproj --scheme App --prefer simulator"
        for command in [
            "xcodebuild test \(project) \(destination) \(selection)",
            "xcodebuild \(project) \(selection) \(destination) test",
            "xcrun xcodebuild test \(project) -destination \"generic/platform=iOS Simulator\" \(selection)",
        ] {
            #expect(VerificationHook.parse(tool(command, child: "worker")) == .route(expected))
        }
        let workspace = "xcodebuild -workspace 'My App.xcworkspace' -scheme \"My App\" test -only-testing:AppTests/Feed"
        #expect(
            VerificationHook.parse(tool(workspace + " " + destination))
                == .route("test AppTests/Feed --project 'My App.xcworkspace' --scheme 'My App' --prefer simulator")
        )
    }

    @Test func preservesExistingEnforcementForNonportableTests() {
        let base = "xcodebuild test -project App.xcodeproj -scheme App -only-testing:AppTests/Feed"
        let simulator = base + " -destination 'platform=iOS Simulator'"
        for command in [
            base + " -destination 'platform=iOS Simulator,id=example'",
            base + " -destination 'platform=iOS Simulator,name=iPhone'",
            base + " -destination 'platform=iOS Simulator,OS=latest'",
            simulator + " -configuration Release", simulator + " -resultBundlePath output",
            simulator + " -destination 'platform=iOS Simulator'", simulator + " -scheme Other",
            simulator + " CODE_SIGNING_ALLOWED=NO", simulator + " | tail", simulator + " && pwd",
            simulator + " -only-testing:--wait", simulator + " -only-testing:$SUITE",
            simulator + " -only-testing:AppTests//method", simulator + " -workspace Other.xcworkspace",
            "xcodebuild test -project App.xcodeproj -scheme App -destination 'platform=iOS Simulator'",
        ] {
            #expect(VerificationHook.parse(tool(command)) == nil)
            #expect(SimulatorIntent.parse(tool(command)) == .block)
        }
        for command in [
            base + " -destination 'platform=macOS'", base + " -destination 'generic/platform=iOS'",
            "xcodebuild test -scheme App -only-testing:AppTests/Feed",
            "xcodebuild test -project App.xcodeproj -only-testing:AppTests/Feed",
            "echo '\(base)'", "xcodebuild test -project App.xcodeproj -scheme '$APP' -only-testing:AppTests/Feed",
        ] {
            #expect(VerificationHook.parse(tool(command)) == nil)
        }
        var background = tool(simulator)
        background.toolInput?.background = true
        #expect(VerificationHook.parse(background) == nil)
        #expect(SimulatorIntent.parse(background) == .block)
    }

    @Test func leavesReadOnlyCallsAndUnrelatedTextAlone() {
        for command in [
            "simless status --json", "simless --help", "simless test --help", "simless clean -h", "simless doctor",
            "simless version",
            "simless init", "cat simless", "simless-test test", "rg 'simless up' .",
            "redline verify simless up", "redline verify test AppTests/Feed --prefer simless",
            "echo 'one; simless test AppTests'", "printf simless test", "pwd # simless up",
            "cat .simless.json && ls simless", "python3 check_simless.py",
            "bash -c 'echo simless up'", "zsh inspect.sh 'simless up'", "sh -c 'simless status'",
        ] {
            #expect(VerificationHook.parse(tool(command)) == nil)
        }
        var event = tool("simless up")
        event.toolName = "Write"
        #expect(VerificationHook.parse(event) == nil)
        event = tool("simless up")
        event.toolInput?.background = true
        #expect(VerificationHook.parse(event) == .deny)
    }

    @Test func blocksUnsafeRewrites() {
        for command in [
            "simless up && echo ok", "cd project; simless up", "simless render Feed >file",
            "env SIMLESS_DISK_LIMIT_GB=140 simless up", "/usr/local/bin/simless reload",
            "simless clean", "simless down --all", "simless calibrate", "simless -v test Feed",
            "echo $(simless up)", "pwd\nsimless test AppTests", "simless up &",
            "simless status && simless test AppTests", "redline verify simless up; simless up",
            "simless test $TEST", "'simless' test Feed", "command simless test Feed",
            "/bin/zsh -lc 'simless test Feed'", "bash --norc -c \"cd repo && simless up\"",
            "eval 'simless up'", "sh -c 'simless clean'",
        ] {
            #expect(VerificationHook.parse(tool(command)) == .deny)
        }
    }

    @Test(arguments: Agent.allCases) func sessionAndChildGetGuidanceAndCheckedReplacement(_ agent: Agent) throws {
        let id = try connect(agent)
        let guide = try output(start(agent, link: id))
        #expect(guide["hookEventName"] as? String == "SessionStart")
        #expect(guide["additionalContext"] as? String == VerificationHook.instructions)
        #expect(MCPServer.instructions.contains(VerificationHook.instructions))
        let child = try output(start(agent, link: id, child: "child"))
        #expect(child["hookEventName"] as? String == "SubagentStart")
        #expect(child["additionalContext"] as? String == VerificationHook.instructions)
        let original = "simless test AppTests/Feed"
        let event = tool(original, child: "child")
        let input = Data(#"{"tool_input":{"command":"simless test AppTests/Feed","timeout":200}}"#.utf8)
        let data = try #require(
            try store.verificationReply(event, agent: agent, link: id, input: input, settings: settings)
        )
        let result = try output(data)
        let update = try #require(result["updatedInput"] as? [String: Any])
        #expect(update["command"] as? String == "'/usr/bin/true' verify " + original)
        if agent == .claude {
            #expect(result["permissionDecision"] == nil)
            #expect(update["timeout"] as? Int == 200)
        } else {
            #expect(result["permissionDecision"] as? String == "allow")
        }
        #expect(try store.activeSessions().sessions.first?.pending == ["call"])
        let done = SessionEvent(
            sessionID: "chat",
            hookEventName: "PostToolUse",
            cwd: root.url.path,
            toolName: "Bash",
            toolUseID: "call",
            toolInput: .init(command: original),
            agentID: "child"
        )
        #expect(VerificationHook.parse(done) == nil)
        try store.receive(done, agent: agent, connection: id)
        #expect(try store.activeSessions().sessions.first?.pending.isEmpty == true)
    }

    @Test func unqualifiedXcodeCommandsRequireTheConfiguredProjectAndScheme() throws {
        let id = try connect(.claude)
        _ = try start(.claude, link: id)
        let input = Data(#"{"tool_input":{}}"#.utf8)
        func reply(_ project: String, _ scheme: String) throws -> Data? {
            let event = tool("xcodebuild test -project \(project) -scheme \(scheme) -only-testing:AppTests")
            return try store.verificationReply(event, agent: .claude, link: id, input: input, settings: settings)
        }
        #expect(try reply("App.xcodeproj", "App") == nil)
        let config = root.url.appending(component: ".simless.json")
        try Data("{}".utf8).write(to: config)
        #expect(try reply("App.xcodeproj", "App") == nil)
        let valid = #"{"project":"App.xcodeproj","scheme":"App","testTarget":"AppTests"}"#
        try Data(valid.utf8).write(to: config)
        #expect(try reply("App.xcodeproj", "App") == nil)
        for name in ["Mac.xcodeproj", "App.xcodeproj"] {
            try FileManager.default.createDirectory(
                at: root.url.appending(component: name),
                withIntermediateDirectories: true
            )
        }
        #expect(try reply("Mac.xcodeproj", "App") == nil)
        #expect(try reply("App.xcodeproj", "Mac-destination") == nil)
        #expect(try store.activeSessions().sessions.first?.pending.isEmpty == true)
        let response = try #require(try reply("./App.xcodeproj", "App"))
        let update = try #require(output(response)["updatedInput"] as? [String: Any])
        #expect((update["command"] as? String)?.contains("verify test AppTests ") == true)
    }

    @Test(arguments: Agent.allCases) func inactiveLinksCannotRedirect(_ agent: Agent) throws {
        let id = try connect(agent)
        _ = try start(agent, link: id)
        let event = tool("simless up")
        let stale = try store.verificationReply(event, agent: agent, link: UUID(), input: Data(), settings: settings)
        #expect(stale?.isEmpty == true)
        try Data(#"{"disableAllHooks":true}"#.utf8).write(to: settings)
        let disabled = try store.verificationReply(event, agent: agent, link: id, input: Data(), settings: settings)
        #expect(disabled?.isEmpty == true)
        #expect(try store.activeSessions().sessions.first?.pending.isEmpty == true)
    }

    @Test func codexReviewsTheReplacementWithoutStartingWork() throws {
        let id = try connect(.codex)
        _ = try start(.codex, link: id)
        let before = try store.activeSessions()
        let event = tool(
            "xcodebuild test -project App.xcodeproj -scheme App -only-testing:AppTests/Feed "
                + "-destination 'platform=iOS Simulator'"
        )
        let review = Data(#"{"review_only":true,"tool_target_is_remote":false}"#.utf8)
        let reviewed = try #require(
            try store.verificationReply(event, agent: .codex, link: id, input: review, settings: settings)
        )
        let result = try output(reviewed)
        let update = try #require(result["updatedInput"] as? [String: Any])
        #expect(result["permissionDecision"] as? String == "allow")
        #expect(
            update["command"] as? String
                == "'/usr/bin/true' verify test AppTests/Feed --project App.xcodeproj --scheme App --prefer simulator"
        )
        #expect(try store.activeSessions() == before)
        let request = Data(#"{"review_only":false,"tool_target_is_remote":false}"#.utf8)
        let routed = try #require(
            try store.verificationReply(event, agent: .codex, link: id, input: request, settings: settings)
        )
        let live = try output(routed)
        let replacement = try #require(live["updatedInput"] as? [String: Any])
        #expect(replacement["command"] as? String == update["command"] as? String)
        #expect(try store.activeSessions().sessions.first?.pending == ["call"])
    }

    @Test func codexDeniesRemoteOrMalformedTargetsWithoutPreparingWork() throws {
        let id = try connect(.codex)
        _ = try start(.codex, link: id)
        let before = try store.activeSessions()
        let event = tool("simless up", child: "worker")
        for flags in [
            #"{"tool_target_is_remote":true}"#,
            #"{"tool_target_is_remote":true,"review_only":true}"#,
            #"{"tool_target_is_remote":"false"}"#,
            #"{"review_only":1}"#,
        ] {
            let input = Data(flags.utf8)
            let response = try #require(
                try store.verificationReply(event, agent: .codex, link: id, input: input, settings: settings)
            )
            let result = try output(response)
            #expect(result["permissionDecision"] as? String == "deny")
            #expect(result["updatedInput"] == nil)
            let reason = try #require(result["permissionDecisionReason"] as? String)
            #expect(reason.contains("redline verify"))
            #expect(try store.activeSessions() == before)
        }
    }

    @Test func deniedCallsNeverLeavePendingWork() throws {
        let id = try connect(.claude)
        _ = try start(.claude, link: id)
        let request = tool("simless test AppTests; echo later")
        let data = try #require(
            try store.verificationReply(request, agent: .claude, link: id, input: Data(), settings: settings)
        )
        #expect(try output(data)["permissionDecision"] as? String == "deny")
        let raw = tool("xcodebuild test -destination 'platform=iOS Simulator'")
        let response = try store.simulatorReply(.block, event: raw, agent: .claude, link: id)
        let reason = try #require(output(response)["permissionDecisionReason"] as? String)
        #expect(reason.contains("redline verify test"))
        #expect(try store.activeSessions().sessions.first?.pending.isEmpty == true)
    }
}
#endif
