#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct IdleSimulatorTests {
    private let folder = TemporaryFolder("IdleSimulator")
    private var store: RunStore { RunStore(HubPaths(root: folder.url)) }
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let link = SessionLink(executable: "/usr/bin/true")

    private func event(
        _ name: String,
        at seconds: TimeInterval,
        agent: Agent = .codex,
        call: String? = nil,
        child: String? = nil,
        tasks: Int? = nil,
        turn: String? = nil,
        command: String? = nil
    ) throws {
        let body = SessionEvent(
            sessionID: "chat",
            hookEventName: name,
            cwd: folder.url.path,
            toolName: call == nil ? nil : "Bash",
            toolUseID: call,
            toolInput: command.map { .init(command: $0) },
            agentID: child,
            turnID: turn,
            backgroundTasks: tasks.map { Array(repeating: SessionEvent.BackgroundTask(), count: $0) }
        )
        try store.receive(body, agent: agent, connection: link.id, now: start.addingTimeInterval(seconds))
    }

    private func boot(_ agent: Agent = .codex, devices: Int = 1, prompted: Bool = true) throws {
        try store.changeSessions { log, _ in log.links[agent.rawValue] = link }
        try event("SessionStart", at: 0, agent: agent)
        if prompted { try event("UserPromptSubmit", at: 0, agent: agent) }
        try store.changeSessions { log, ledger in
            let owner = try #require(log.sessions.first)
            for _ in 0..<devices {
                let phone = ManagedSimulator(
                    id: UUID(),
                    name: "Redline " + UUID().uuidString,
                    profile: .init(type: "iPhone-16", runtime: "iOS-18-0")
                )
                ledger.devices.append(phone)
                let run = try store.claimSimulator(
                    .boot(phone.id.uuidString),
                    owner: owner,
                    agent: agent,
                    ledger: &ledger,
                    cpu: 0,
                    memory: false
                ).0
                let i = try ledger.index(run.id)
                ledger.runs[i].phase = .running
                ledger.runs[i].worker = nil
                ledger.runs[i].bootedAt = start.timeIntervalSince1970
            }
        }
        if prompted { try event("Stop", at: 0, agent: agent, tasks: 0) }
    }

    private func sweep(_ seconds: TimeInterval, connected: Bool = true) throws -> Int {
        var count = 0
        try store.finishSessionBoots(
            now: start.addingTimeInterval(seconds),
            connected: { _, _ in connected },
            reset: { _, _ in count += 1 }
        )
        return count
    }

    @Test func delegatedCodexToolNeedsItsOwnStopAndThirtyIdleMinutes() throws {
        try boot(prompted: false)
        try event("PreToolUse", at: 1, call: "list", turn: "delegated")
        try event("PostToolUse", at: 2, call: "list", turn: "delegated")
        try event("Stop", at: 3, turn: "other")
        #expect(try sweep(2000) == 0)
        try event("Stop", at: 2010, turn: "delegated")
        #expect(try sweep(3809) == 0)
        #expect(try sweep(3810) == 1)
        let owner = try #require(store.activeSessions().sessions.first)
        #expect(!owner.ended && !owner.interrupted)
        #expect(try store.read().runs.first?.sessionEnded == false)
    }

    @Test func anInterceptedBootCanCompleteWithoutAPostToolEvent() throws {
        try boot(prompted: false)
        let request = SessionEvent(
            sessionID: "chat",
            hookEventName: "PreToolUse",
            toolName: SimulatorIntent.xcode + "boot_sim",
            toolUseID: "boot",
            turnID: "delegated"
        )
        // Redline runs the boot itself. Codex never executes the original tool.
        try store.changeSessions { log, _ in
            log.sessions[0].observe(request, agent: .codex, now: start.addingTimeInterval(1))
        }
        try event("Stop", at: 5, turn: "delegated")
        #expect(try sweep(1804) == 0)
        #expect(try sweep(1805) == 1)
    }

    @Test(arguments: [false, true])
    func aToolIDCannotReplaceAPromptWithoutATurnID(endSession: Bool) throws {
        try boot(prompted: false)
        try event("UserPromptSubmit", at: 1)
        try event("PreToolUse", at: 2, call: "list", turn: "tool-turn")
        try event("PostToolUse", at: 3, call: "list", turn: "tool-turn")
        try event("Stop", at: 4, turn: "tool-turn")
        #expect(try sweep(2000) == 0)
        try event("Stop", at: 2010)
        if endSession {
            try event("SessionEnd", at: 2011)
            #expect(try sweep(2012) == 1)
        } else {
            #expect(try sweep(3809) == 0)
            #expect(try sweep(3810) == 1)
        }
    }

    @Test func conflictingToolTurnsKeepTheReservation() throws {
        try boot(prompted: false)
        try event("PreToolUse", at: 1, call: "one", turn: "first")
        try event("PreToolUse", at: 2, call: "two", turn: "second")
        try event("PostToolUse", at: 3, call: "two", turn: "second")
        try event("PostToolUse", at: 4, call: "one", turn: "first")
        try event("Stop", at: 5, turn: "first")
        #expect(try sweep(2000) == 0)
        #expect(try store.activeSessions().sessions.first?.activity?.uncertain == true)
    }

    @Test func claudeToolsStillNeedAPrompt() throws {
        try boot(.claude, prompted: false)
        try event("PreToolUse", at: 1, agent: .claude, call: "list", turn: "unprompted")
        try event("PostToolUse", at: 2, agent: .claude, call: "list", turn: "unprompted")
        try event("Stop", at: 3, agent: .claude, tasks: 0, turn: "unprompted")
        #expect(try sweep(2000) == 0)
    }

    @Test func aDelegatedTurnCannotReuseThePreviousStop() throws {
        try boot()
        try event("PreToolUse", at: 10, call: "list", turn: "next")
        try event("PostToolUse", at: 11, call: "list", turn: "next")
        try event("Stop", at: 12)
        #expect(try sweep(2000) == 0)
        try event("PreToolUse", at: 2001, call: "slow", turn: "next")
        try event("Stop", at: 2002, turn: "next")
        #expect(try sweep(4000) == 0)
        try event("PostToolUse", at: 4010, call: "slow", turn: "next")
        #expect(try sweep(5809) == 0)
        #expect(try sweep(5810) == 1)
    }

    @Test func aChildOrUnmatchedStopCannotCompleteADelegatedTurn() throws {
        try boot(prompted: false)
        try event("Stop", at: 1, turn: "orphan")
        try event("PreToolUse", at: 2, call: "tool", child: "child", turn: "child-turn")
        try event("PostToolUse", at: 3, call: "tool", child: "child", turn: "child-turn")
        try event("Stop", at: 4, turn: "child-turn")
        #expect(try sweep(2000) == 0)
        try event("PreToolUse", at: 2010, call: "parent", turn: "parent-turn")
        try event("PostToolUse", at: 2011, call: "parent", turn: "parent-turn")
        try event("Stop", at: 2012, child: "child", turn: "parent-turn")
        #expect(try sweep(4000) == 0)
        try event("Interrupt", at: 4010, turn: "parent-turn")
        try event("Stop", at: 4011, turn: "parent-turn")
        #expect(try sweep(6000) == 0)
    }

    @Test(arguments: ["", String(repeating: "x", count: 257)])
    func invalidDelegatedTurnIDsCannotAuthorizeCleanup(_ id: String) throws {
        try boot(prompted: false)
        try event("PreToolUse", at: 1, call: "list", turn: id)
        try event("PostToolUse", at: 2, call: "list", turn: id)
        try event("Stop", at: 3, turn: id)
        #expect(try sweep(2000) == 0)
    }

    @Test(arguments: Agent.allCases)
    func idleResetsOnlyTheBootsAndKeepsTheChatOpen(_ agent: Agent) throws {
        try boot(agent, devices: 2)
        #expect(try sweep(1799) == 0)
        #expect(try sweep(1800, connected: false) == 0)
        #expect(try sweep(1800) == 2)
        #expect(try sweep(3600) == 0)
        let owner = try #require(store.activeSessions().sessions.first)
        #expect(!owner.ended && !owner.interrupted)
        let ledger = try store.read()
        #expect(ledger.simulatorCount == 0)
        #expect(ledger.runs.allSatisfy { $0.phase == .finished && !$0.sessionEnded })
        try event("UserPromptSubmit", at: 3601, agent: agent)
        #expect(try store.activeSessions().sessions.first?.id == owner.id)
    }

    @Test func lateActivityBetweenScanAndResetRetainsTheReservation() throws {
        try boot()
        try store.finishSessionBoots(
            now: start.addingTimeInterval(1800),
            connected: { _, _ in
                do { try event("UserPromptSubmit", at: 1800, turn: "new") } catch { Issue.record(error) }
                return true
            },
            reset: { _, _ in Issue.record("A new turn owns this reservation.") }
        )
        try event("Stop", at: 1850, turn: "old")
        #expect(try sweep(5000) == 0)
        try event("Stop", at: 5050, turn: "new")
        #expect(try sweep(6849) == 0)
        #expect(try sweep(6850) == 1)
    }

    @Test func subagentsAndToolsHoldUntilTheFinalCompletion() throws {
        try boot()
        try event("SubagentStart", at: 150, child: "one")
        try event("SubagentStart", at: 170, child: "two")
        try event("SubagentStop", at: 200, child: "one")
        #expect(try sweep(3000) == 0)
        try event("PreToolUse", at: 3001, call: "slow", child: "two")
        try event("SubagentStop", at: 3100, child: "two")
        #expect(try sweep(6000) == 0)
        try event("PostToolUse", at: 6010, call: "slow", child: "two")
        #expect(try sweep(7809) == 0)
        #expect(try sweep(7810) == 1)
    }

    @Test func claudeRequiresAConfirmedEmptyTaskSnapshot() throws {
        try boot(.claude)
        try event("Stop", at: 100, agent: .claude, tasks: 1)
        #expect(try sweep(2100) == 0)
        try event("Stop", at: 2200, agent: .claude)
        #expect(try sweep(4200) == 0)
        try event("Stop", at: 4300, agent: .claude, tasks: 0)
        #expect(try sweep(6100) == 1)
    }

    @Test(arguments: ["Interrupt", "StopFailure"])
    func stoppedTurnCancelsOnlyPendingLaunches(_ hook: String) throws {
        let agent: Agent = hook == "Interrupt" ? .codex : .claude
        try boot(agent, devices: 2)
        try store.change { ledger in
            ledger.runs[1].phase = .queued
            ledger.runs[1].device = nil
            ledger.runs[1].reason = "Waiting for simulator capacity."
        }
        try event(hook, at: 5, agent: agent, child: "child")
        #expect(try store.read().runs.last?.phase == .queued)
        try event(hook, at: 6, agent: agent)
        try event("UserPromptSubmit", at: 7, agent: agent)
        #expect(try store.read().runs.map(\.phase) == [.running, .cancelled])
    }

    @Test func aBackgroundShellOrInterruptionCannotAuthorizeReset() throws {
        try boot()
        try event("PreToolUse", at: 1, call: "build", command: "sleep 7200 &")
        try event("PostToolUse", at: 2, call: "build")
        #expect(try sweep(3600) == 0)
        try event("SessionEnd", at: 3601)
        #expect(try sweep(7200) == 0)
        #expect(try store.activeSessions().sessions.first?.interrupted == true)
    }

    @Test func queuedBootGetsAFullIntervalAndOldReservationsStayProtected() throws {
        try boot()
        try store.change { $0.runs[0].bootedAt = nil }
        #expect(try sweep(3000) == 0)
        try store.change { $0.runs[0].bootedAt = start.timeIntervalSince1970 + 3000 }
        #expect(try sweep(4799) == 0)
        try store.change { $0.runs[0].sessionBoot = nil }
        #expect(try sweep(4800) == 0)
    }

    @Test func aFailedResetIsIsolatedAfterOneRetry() throws {
        try boot()
        var attempts = 0
        try store.finishSessionBoots(
            now: start.addingTimeInterval(1800),
            connected: { _, _ in true },
            reset: { _, _ in
                attempts += 1
                throw RunProblem("Test reset failed.")
            }
        )
        #expect(attempts == 2)
        #expect(try store.read().runs.first?.phase == .isolated)
        #expect(try sweep(4800) == 0)
    }

    @Test func idleReleaseCannotEndTheSessionOrRemoveItsFiles() throws {
        try boot()
        try store.change {
            $0.limits.cleanScratch = true
            $0.limits.minimumGB = Int.max
        }
        try event("PreToolUse", at: 1, call: "tool")
        let file = try store.saveScratch("note", data: Data([1]), environment: ["CODEX_THREAD_ID": "chat"])
        try event("PostToolUse", at: 10, call: "tool")
        #expect(try sweep(1809) == 0)
        #expect(try sweep(1810) == 1)
        try store.relieveDisk()
        #expect(FileManager.default.fileExists(atPath: file.path))
        try event("SessionEnd", at: 2000)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func interruptedTurnCannotBeReleasedByALateStop() throws {
        try boot()
        try event("UserPromptSubmit", at: 10, turn: "old")
        try event("Interrupt", at: 20, turn: "old")
        try event("Stop", at: 25, turn: "old")
        #expect(try sweep(2000) == 0)
        try event("UserPromptSubmit", at: 2500, turn: "fresh")
        try event("Stop", at: 2550, turn: "fresh")
        #expect(try sweep(4350) == 1)
    }

    @Test func aReturnedCommandWithAContinuingTerminalBlocksRelease() throws {
        try boot()
        try event("PreToolUse", at: 10, call: "call")
        let body =
            #"{"session_id":"chat","hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"call","tool_response":{"session_id":42,"output":"PRIVATE"}}"#
        let event = try JSONDecoder().decode(SessionEvent.self, from: Data(body.utf8))
        try store.receive(event, agent: .codex, connection: link.id, now: start.addingTimeInterval(15))
        #expect(try sweep(7200) == 0)
        let log = try store.activeSessions()
        #expect(log.sessions[0].pending.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(log), as: UTF8.self).contains("PRIVATE"))
    }

    @Test func subagentSnapshotDoesNotStoreCommandText() throws {
        try boot(.claude)
        try event("SubagentStart", at: 5, agent: .claude, child: "child")
        let payload =
            #"{"session_id":"chat","hook_event_name":"SubagentStop","agent_id":"child","last_assistant_message":"PRIVATE","background_tasks":[{"id":"t","type":"shell","command":"PRIVATE"}]}"#
        let update = try JSONDecoder().decode(SessionEvent.self, from: Data(payload.utf8))
        try store.receive(update, agent: .claude, connection: link.id, now: start.addingTimeInterval(15))
        #expect(try sweep(3600) == 0)
        let log = try store.activeSessions()
        #expect(!String(decoding: try JSONEncoder().encode(log), as: UTF8.self).contains("PRIVATE"))
        try event("Stop", at: 4000, agent: .claude, tasks: 0)
        #expect(try sweep(5800) == 1)
    }
}
#endif
