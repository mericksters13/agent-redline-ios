#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct SimulatorInterceptTests {
    private let root = TemporaryFolder("SimulatorIntercept")
    private var store: RunStore { RunStore(HubPaths(root: root.url)) }
    private let owner = AgentSession(link: UUID(), agent: "claude", key: "one", project: "Demo")
    private let phone = ManagedSimulator(
        id: UUID(),
        name: "Redline " + UUID().uuidString,
        profile: .init(type: "iPhone-16", runtime: "iOS-18-0")
    )

    private func claim(
        _ intent: SimulatorIntent,
        _ ledger: inout RunLedger,
        as session: AgentSession? = nil,
        free: Int? = 100,
        cpu: Int? = 10,
        memory: Bool = false
    ) throws -> SimulatorRun {
        try store.claimSimulator(
            intent,
            owner: session ?? owner,
            agent: .claude,
            ledger: &ledger,
            free: free,
            cpu: cpu,
            memory: memory
        ).0
    }

    @Test func nativeAttachAndExplicitDevice() throws {
        let body =
            #"{"session_id":"one","hook_event_name":"PreToolUse","tool_name":"mcp__Claude_Code_iOS_Simulator__control","tool_input":{"action":"attach"}}"#
        var event = try JSONDecoder().decode(SessionEvent.self, from: Data(body.utf8))
        #expect(SimulatorIntent.parse(event) == .attach(nil))
        event.toolInput?.device = phone.id.uuidString
        #expect(SimulatorIntent.parse(event) == .attach(phone.id.uuidString))
        event.toolInput?.action = "screenshot"
        #expect(SimulatorIntent.parse(event) == .requireOwned(phone.id.uuidString))
        event.toolName = "mcp__XcodeBuildMCP__build_run_sim"
        #expect(SimulatorIntent.parse(event) == .requireOwned(nil))
        event.toolInput?.simulatorId = phone.id.uuidString
        #expect(SimulatorIntent.parse(event) == .requireOwned(phone.id.uuidString))
        event.toolName = "mcp__XcodeBuildMCP__boot_sim"
        #expect(SimulatorIntent.parse(event) == .boot(phone.id.uuidString))
    }

    @Test func shellRequests() {
        func parsed(_ command: String, after: Bool = false) -> SimulatorIntent? {
            SimulatorIntent.parse(
                SessionEvent(
                    sessionID: "one",
                    hookEventName: after ? "PostToolUse" : "PreToolUse",
                    toolName: "Bash",
                    toolInput: .init(command: command)
                )
            )
        }
        let id = phone.id.uuidString
        #expect(parsed("/usr/bin/xcrun simctl boot " + id) == .boot(id))
        #expect(parsed("open -a Simulator") == .attach(nil))
        #expect(parsed("xcrun simctl boot " + id, after: true) == nil)
        #expect(parsed("xcrun simctl list devices -j") == nil)
        #expect(parsed("xcrun simctl bootstatus " + id) == nil)
        #expect(parsed("xcodebuild -destination 'generic/platform=iOS Simulator' build") == nil)
        for command in [
            "xcrun simctl create example", "xcrun simctl clone example copy",
            "xcrun simctl bootstatus booted -b", "echo hi && xcrun simctl boot " + id,
            "xcodebuild test -destination 'platform=iOS Simulator,id=" + id + "'",
        ] {
            #expect(parsed(command) == .block)
        }
    }

    @Test func pressureAndUnknownCapacityDenyBeforeClaim() {
        var ledger = RunLedger(devices: [phone])
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, free: 19) }
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, free: nil) }
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, cpu: 85) }
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, cpu: nil) }
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, memory: true) }
        #expect(ledger.runs.isEmpty)
    }

    @Test func onlyTheOwnerCanReuseTheReservation() throws {
        var ledger = RunLedger(devices: [phone])
        let second = AgentSession(link: owner.link, agent: "claude", key: "two", project: "Demo")
        let run = try claim(.attach(nil), &ledger, free: 20)
        #expect(run.trackingSession == owner.id && run.sessionBoot == true)
        #expect(run.phase == .building)
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger) }
        ledger.runs[0].phase = .running
        let again = try claim(.attach(nil), &ledger, free: 0)
        #expect(again.id == run.id)
        #expect(try claim(.requireOwned(phone.id.uuidString), &ledger).id == run.id)
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, as: second) }
        #expect(throws: RunProblem.self) { try claim(.requireOwned(phone.id.uuidString), &ledger, as: second) }
        #expect(ledger.runs.count == 1)
    }

    @Test func explicitTargetNeverFallsBackOrAdoptsAPersonalDevice() throws {
        var other = phone
        other.id = UUID()
        var ledger = RunLedger(devices: [phone, other])
        #expect(throws: RunProblem.self) { try claim(.boot(UUID().uuidString), &ledger) }
        #expect(throws: RunProblem.self) { try claim(.requireOwned(nil), &ledger) }
        #expect(throws: RunProblem.self) { try claim(.requireOwned(phone.id.uuidString), &ledger) }
        #expect(ledger.runs.isEmpty)
        #expect(try claim(.boot(other.id.uuidString), &ledger).device == other.id)
    }

    @Test func blockedCallIsVisibleAndDoesNotLeavePendingWork() throws {
        try store.changeSessions { log, _ in
            log.links["claude"] = SessionLink(id: owner.link, executable: "/usr/bin/true")
            log.sessions = [owner]
        }
        let event = SessionEvent(
            sessionID: owner.key,
            hookEventName: "PreToolUse",
            toolName: "Bash",
            toolUseID: "denied",
            toolInput: .init(command: "private-argument && xcrun simctl boot example")
        )
        let data = try store.simulatorReply(.block, event: event, agent: .claude, link: owner.link)
        let reply = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: String]])
        #expect(reply["hookSpecificOutput"]?["permissionDecision"] == "deny")
        let session = try #require(store.sessions().sessions.first)
        #expect(session.pending.isEmpty)
        #expect(session.simulatorBlock == "Unsupported simulator start.")
        #expect(try store.read().runs.isEmpty)
    }

    @Test func releaseRequiresTheSameEndedConnection() throws {
        var ledger = RunLedger(devices: [phone])
        var run = try claim(.attach(nil), &ledger)
        run.phase = .running
        var log = SessionLog(
            links: ["claude": SessionLink(id: owner.link, executable: "/usr/bin/true")],
            sessions: [owner]
        )
        #expect(!store.canReleaseBoot(run, log: log))
        log.sessions[0].ended = true
        log.sessions[0].waitingForRelease = true
        #expect(store.canReleaseBoot(run, log: log))
        log.sessions[0].interrupted = true
        #expect(!store.canReleaseBoot(run, log: log))
        log.sessions[0].interrupted = false
        log.sessions.append(owner)
        #expect(!store.canReleaseBoot(run, log: log))
        log.sessions.removeLast()
        run.sessionBoot = nil
        #expect(!store.canReleaseBoot(run, log: log))
        run.sessionBoot = true
        log.links.removeAll()
        #expect(!store.canReleaseBoot(run, log: log))
    }

    @Test(arguments: Agent.allCases) func upgradeOnlyIntactConnections(_ agent: Agent) throws {
        let settings = root.url.appending(component: "settings.json")
        try store.setTracking(agent, executable: "/usr/bin/true", file: settings)
        let link = try #require(store.sessions().links[agent.rawValue])
        let current = try String(contentsOf: settings, encoding: .utf8)
        let old = current.replacing("|" + SimulatorIntent.tools, with: "").replacing(
            #""timeout" : 45"#,
            with: #""timeout" : 5"#
        )
        try Data(old.utf8).write(to: settings)
        #expect(!link.installed(agent, in: settings))
        try link.upgradeSimulatorMatcher(agent, file: settings)
        #expect(link.installed(agent, in: settings))
        try link.upgradeSimulatorMatcher(agent, file: settings)
        #expect(try String(contentsOf: settings, encoding: .utf8) == current)
        let custom = old.replacing("Redline session tracking", with: "Customized")
        try Data(custom.utf8).write(to: settings)
        try link.upgradeSimulatorMatcher(agent, file: settings)
        #expect(try String(contentsOf: settings, encoding: .utf8) == custom)
    }
}
#endif
