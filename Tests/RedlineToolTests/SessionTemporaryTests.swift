#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct SessionTemporaryTests {
    private let root = TemporaryFolder("CommandFiles")
    private var store: RunStore { RunStore(HubPaths(root: root.url)) }

    private func tool(_ command: String, _ name: String = "PreToolUse", call: String = "call") -> SessionEvent {
        SessionEvent(
            sessionID: "example",
            hookEventName: name,
            cwd: root.url.path,
            toolName: "Bash",
            toolUseID: call,
            toolInput: .init(command: command)
        )
    }

    @Test func leaveCompoundAndBackgroundCommandsAlone() {
        for command in [
            "", "python3 script.py &", "mktemp; pwd", "node one | cat", "mktemp\nls",
            "xcrun $(pwd)", "xcodebuild TMPDIR=/tmp", "swift test >log", "sudo node", "./mktemp", "unknown",
        ] {
            #expect(tool(command).temporaryCommand == nil)
        }
        var event = tool("mktemp")
        event.toolInput?.background = true
        #expect(event.temporaryCommand == nil)
        event.toolInput?.background = false
        event.agentID = "child"
        #expect(event.temporaryCommand == nil)
    }

    @Test(arguments: Agent.allCases) func routeAndRelease(_ agent: Agent) throws {
        let fm = FileManager.default
        try store.setTracking(agent, executable: "/usr/bin/true", file: root.url.appending(component: "settings.json"))
        let id = try #require(store.sessions().links[agent.rawValue]?.id)
        var event = tool("python3 sample.py", "SessionStart")
        try store.receive(event, agent: agent, connection: id)
        event = tool("python3 sample.py", "PreToolUse")
        #expect(try store.receive(event, agent: agent, connection: id) == nil)
        event = tool("python3 sample.py", "PostToolUse")
        try store.receive(event, agent: agent, connection: id)
        try store.change {
            $0.limits.routeTemporary = true
            $0.limits.minimumGB = Int.max
        }
        event = tool("python3 sample.py", "PreToolUse", call: "next")
        let replacement = try store.receive(event, agent: agent, connection: id)
        let command = try #require(replacement)
        let job = try #require(store.sessions().sessions.first?.temporary?["next"])
        defer { try? fm.removeItem(at: job.folder) }
        #expect(command == "TMPDIR=\(job.folder.path) python3 sample.py")
        #expect(try store.receive(event, agent: agent, connection: id) == nil)
        let input = Data(#"{"tool_input":{"command":"python3 sample.py","timeout":200}}"#.utf8)
        let response = try SessionEvent.reply(command, input: input, agent: agent)
        let body = try #require(JSONSerialization.jsonObject(with: response) as? [String: [String: Any]])
        let output = try #require(body["hookSpecificOutput"])
        let update = try #require(output["updatedInput"] as? [String: Any])
        #expect(update["command"] as? String == command)
        if agent == .claude {
            #expect(update["timeout"] as? Int == 200)
            #expect(output["permissionDecision"] == nil)
        } else {
            #expect(output["permissionDecision"] as? String == "allow")
        }
        let disposable = job.folder.appending(component: "test.py")
        let changed = job.folder.appending(component: "changed")
        let shared = job.folder.appending(component: "shared")
        let nested = job.folder.appending(path: "child")
        let late = job.folder.appending(component: "late")
        let outside = root.url.appending(component: "source")
        let link = job.folder.appending(component: "link")
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        for url in [disposable, changed, shared, outside, nested.appending(component: "other")] {
            try Data([1]).write(to: url)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        event = tool("python3 sample.py", "PostToolUse", call: "next")
        try store.receive(event, agent: agent, connection: id)
        #expect(try store.sessions().sessions.first?.temporaryCount == 3)
        try fm.linkItem(at: shared, to: job.folder.appending(component: "other"))
        try Data([2]).write(to: changed)
        try Data([1]).write(to: late)
        event = tool("python3 sample.py", "SessionEnd")
        try store.receive(event, agent: agent, connection: id)
        #expect(!fm.fileExists(atPath: disposable.path))
        for url in [changed, shared, nested.appending(component: "other"), outside, link, late] {
            #expect(fm.fileExists(atPath: url.path))
        }
        #expect(try store.sessions().sessions.first?.removed == 1)
        let saved = String(decoding: try JSONEncoder().encode(store.sessions()), as: UTF8.self)
        #expect(!saved.contains("python3 sample.py"))
    }

    @Test func cleanupStopsWhenTheLimitIsMet() throws {
        var job = try SessionTemporary.create()
        defer { try? FileManager.default.removeItem(at: job.folder) }
        for name in ["one", "two"] {
            try Data([1]).write(to: job.folder.appending(component: name))
        }
        job.capture(limit: 2)
        var samples = [39, 40]
        let limits = RunLimits(minimumGB: 40)
        let removed = job.clean { limits.belowMinimum(samples.removeFirst()) }
        #expect(removed == 1 && job.files.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.folder.path).count == 1)
    }

    @Test func incompleteCommandKeepsFiles() throws {
        try store.setTracking(.codex, executable: "/usr/bin/true", file: root.url.appending(component: "hooks.json"))
        let id = try #require(store.sessions().links["codex"]?.id)
        try store.change {
            $0.limits.routeTemporary = true
            $0.limits.minimumGB = Int.max
        }
        var event = tool("mktemp", "SessionStart")
        try store.receive(event, agent: .codex, connection: id)
        event = tool("mktemp", "PreToolUse")
        try store.receive(event, agent: .codex, connection: id)
        let job = try #require(store.sessions().sessions.first?.temporary?["call"])
        defer { try? FileManager.default.removeItem(at: job.folder) }
        let file = job.folder.appending(component: "in-progress")
        try Data([1]).write(to: file)
        event = tool("mktemp", "SessionEnd")
        try store.receive(event, agent: .codex, connection: id)
        #expect(try store.sessions().sessions.first?.interrupted == true)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
