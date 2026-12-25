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
        cpu: Int? = 10,
        memory: Bool = false
    ) throws -> SimulatorRun {
        try store.claimSimulator(
            intent,
            owner: session ?? owner,
            agent: .claude,
            ledger: &ledger,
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

    @Test func thirdStartQueuesEvenWhenCPUIsBusy() throws {
        var second = phone
        second.id = UUID()
        var third = phone
        third.id = UUID()
        var ledger = RunLedger(devices: [phone, second, third])
        for (index, device) in [phone, second].enumerated() {
            _ = try claim(.boot(device.id.uuidString), &ledger)
            ledger.runs[index].phase = .running
        }
        let request = try claim(.attach(third.id.uuidString), &ledger, cpu: 99)
        #expect(request.phase == .queued)
        #expect(request.reason == "Waiting for simulator capacity.")
        #expect(request.device == nil && request.worker == nil)
        #expect(request.trackingSession == owner.id && request.sessionBoot == true)
        #expect(try claim(.boot(third.id.uuidString), &ledger).id == request.id)
        #expect(ledger.runs.count == 3 && ledger.simulatorCount == 2)
        let log = SessionLog(
            links: ["claude": SessionLink(id: owner.link, executable: "/usr/bin/true")],
            sessions: [owner]
        )
        ledger.runs[0].phase = .resetting
        #expect(try ledger.nextBoot(log: log, cpu: 0, memory: false) == nil)
        ledger.runs[0].phase = .finished
        #expect(try ledger.nextBoot(log: log, cpu: 85, memory: false) == nil)
        #expect(ledger.runs[2].reason == "CPU use reached the 85% limit.")
        #expect(try ledger.nextBoot(log: log, cpu: 0, memory: true) == nil)
        let resultClaim = try ledger.nextBoot(log: log, cpu: 10, memory: false)
        let result = try #require(resultClaim)
        #expect(result.0.id == request.id && result.1.id == third.id)
        #expect(result.0.phase == .building && result.0.reason == nil)
        #expect(ledger.simulatorCount == 2 && ledger.runs[1].phase == .running)
        #expect(try ledger.nextBoot(log: log, cpu: 10, memory: false) == nil)
    }

    private func waitingSession() throws -> SimulatorRun {
        var second = phone
        second.id = UUID()
        return try store.changeSessions { log, ledger in
            log.links["claude"] = SessionLink(id: owner.link, executable: "/usr/bin/true")
            log.sessions = [owner]
            ledger.limits.parallel = 1
            ledger.devices = [phone, second]
            _ = try claim(.boot(phone.id.uuidString), &ledger)
            ledger.runs[0].phase = .running
            return try claim(.boot(second.id.uuidString), &ledger)
        }
    }

    @Test(arguments: ["end", "disconnect", "cancel", "interrupt"]) func waitingCannotOutliveItsOwner(_ how: String)
        throws
    {
        let request = try waitingSession()
        switch how {
        case "cancel": _ = try store.cancel(request.id)
        case "disconnect":
            try store.setTracking(.claude, executable: nil, file: root.url.appending(component: "settings.json"))
        default:
            try store.receive(
                SessionEvent(
                    sessionID: owner.key,
                    hookEventName: "SessionEnd",
                    reason: how == "interrupt" ? "interrupt" : "exit"
                ),
                agent: .claude,
                connection: owner.link
            )
        }
        var ledger = try store.read()
        #expect(ledger.runs[1].phase == .cancelled && ledger.runs[0].phase == .running)
        ledger.runs[0].phase = .finished
        #expect(try ledger.nextBoot(log: store.activeSessions(), cpu: 0, memory: false) == nil)
    }

    @Test func olderWaiterGetsFirstFreeSlotAcrossModels() throws {
        let waiting = try waitingSession()
        var ledger = try store.read()
        let pad = ManagedSimulator(
            id: UUID(),
            name: "Redline " + UUID().uuidString,
            profile: .init(type: "iPad-Pro", runtime: phone.profile.runtime)
        )
        ledger.devices.append(pad)
        ledger.runs[0].phase = .finished
        let later = try claim(.boot(pad.id.uuidString), &ledger)
        #expect(later.waitingForBoot)
        let log = try store.activeSessions()
        let firstClaim = try ledger.nextBoot(log: log, cpu: 0, memory: false)
        let first = try #require(firstClaim)
        #expect(first.0.id == waiting.id)
        ledger.runs[1].phase = .finished
        let nextClaim = try ledger.nextBoot(log: log, cpu: 0, memory: false)
        let next = try #require(nextClaim)
        #expect(next.0.id == later.id && next.1.id == pad.id)
    }

    @Test(arguments: [true, false]) func anyPhoneKeepsItsPlaceWhenADifferentModelBecomesFree(ownIsolated: Bool) throws {
        let second = ManagedSimulator(
            id: UUID(),
            name: "Redline " + UUID().uuidString,
            profile: .init(type: "iPhone-17", runtime: phone.profile.runtime)
        )
        let other = AgentSession(link: owner.link, agent: "claude", key: "two", project: "Demo")
        var ledger = RunLedger(devices: [phone, second])
        _ = try claim(.boot(phone.id.uuidString), &ledger, as: ownIsolated ? owner : other)
        ledger.runs[0].phase = .isolated
        _ = try claim(.boot(second.id.uuidString), &ledger, as: other)
        ledger.runs[1].phase = .running
        let any = try claim(.attach(nil), &ledger)
        let specific = try claim(.attach(phone.profile.modelName), &ledger, as: ownIsolated ? other : owner)
        #expect(any.waitingForBoot && specific.waitingForBoot && any.id != specific.id)
        ledger = try HubPaths.decoder.decode(RunLedger.self, from: HubPaths.encoder.encode(ledger))
        ledger.runs[1].phase = .finished
        #expect(try claim(.attach(nil), &ledger).id == any.id)
        #expect(ledger.runs.count == 4)
        let later = try claim(.boot(second.id.uuidString), &ledger, as: other)
        #expect(later.waitingForBoot)
        let log = SessionLog(
            links: ["claude": SessionLink(id: owner.link, executable: "/usr/bin/true")],
            sessions: [owner, other]
        )
        let first = try ledger.nextBoot(log: log, cpu: 0, memory: false)
        #expect(first?.0.id == any.id && first?.1 == second)
        #expect(first?.0.request.profile == second.profile)
        #expect(first?.0.request.task == "Open " + second.profile.modelName)
        ledger.runs[2].phase = .finished
        let next = try ledger.nextBoot(log: log, cpu: 0, memory: false)
        #expect(next?.0.id == later.id && next?.1 == second)
        #expect(ledger.runs[3].waitingForBoot && ledger.runs[3].request.profile == phone.profile)
    }

    @Test func queuedBootYieldsToOtherChecksAfterHubStops() throws {
        let waiting = try waitingSession()
        try store.startWaitingBoot()
        var ledger = try store.read()
        let until = try #require(ledger.runs[1].waitingUntil)
        #expect(until > Date.now)
        ledger.runs[0].phase = .finished
        var check = waiting.request
        check.key = UUID().uuidString
        check.session = "other"
        check.profile = .init(type: "iPad-Pro", runtime: phone.profile.runtime)
        let pad = ManagedSimulator(id: UUID(), name: "Redline " + UUID().uuidString, profile: check.profile)
        ledger.devices.append(pad)
        let held = try ledger.claim(check, pressure: nil, now: until.addingTimeInterval(-1))
        #expect(held.phase == .queued && held.reason == "An earlier request is waiting for a slot.")
        let started = try ledger.claim(check, pressure: nil, now: until.addingTimeInterval(1))
        #expect(started.phase == .building && started.device == pad.id)
        #expect(ledger.runs[1].waitingForBoot && ledger.runs[1].id == waiting.id)
    }

    @Test func interruptedTurnCannotStartAQueuedBoot() throws {
        _ = try waitingSession()
        var ledger = try store.read()
        ledger.runs[0].phase = .finished
        var log = try store.activeSessions()
        log.sessions[0].activity = SimulatorActivity(lastEvent: 0, interrupted: true)
        #expect(try ledger.nextBoot(log: log, cpu: 0, memory: false) == nil)
        #expect(ledger.runs[1].phase == .cancelled)
    }

    @Test func missingDeviceOrStaleOwnerCancelsAfterRestart() throws {
        _ = try waitingSession()
        for missing in [true, false] {
            var ledger = try store.read()
            var log = try store.activeSessions()
            ledger.runs[0].phase = .finished
            if missing { ledger.devices.removeLast() } else { log.links.removeAll() }
            #expect(try ledger.nextBoot(log: log, cpu: 10, memory: false) == nil)
            #expect(ledger.runs[1].phase == .cancelled)
        }
    }

    @Test func queueReplyDoesNotReportTheSimulatorAsStarted() throws {
        let waiting = try waitingSession()
        let target = try #require(waiting.requestedDevice)
        let event = SessionEvent(
            sessionID: owner.key,
            hookEventName: "PreToolUse",
            toolName: SimulatorIntent.control,
            toolInput: .init(action: "attach", device: target.uuidString)
        )
        let raw = try store.simulatorReply(.attach(target.uuidString), event: event, agent: .claude, link: owner.link)
        let data = try #require(JSONSerialization.jsonObject(with: raw) as? [String: [String: String]])
        #expect(data["hookSpecificOutput"]?["permissionDecision"] == "deny")
        #expect(data["hookSpecificOutput"]?["permissionDecisionReason"]?.contains("queued") == true)
        #expect(try store.read().runs.count == 2)
        #expect(try store.activeSessions().sessions[0].simulatorBlock == nil)
    }

    @Test func memoryPressureAndUnknownCPUDenyBeforeClaim() {
        var ledger = RunLedger(devices: [phone])
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, cpu: nil) }
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger, memory: true) }
        #expect(ledger.runs.isEmpty)
    }

    @Test func belowCleanupTargetCPUStillQueuesAndResumesTheSameBoot() throws {
        var ledger = RunLedger(limits: RunLimits(minimumGB: Int.max), devices: [phone])
        let log = SessionLog(
            links: ["claude": SessionLink(id: owner.link, executable: "/usr/bin/true")],
            sessions: [owner]
        )
        let pending = try claim(.attach(nil), &ledger, cpu: 85)
        #expect(pending.waitingForBoot && pending.reason == "CPU use reached the 85% limit.")
        #expect(ledger.simulatorCount == 0)
        let admitted = try ledger.nextBoot(log: log, cpu: 84, memory: false)
        #expect(admitted?.0.id == pending.id && admitted?.1.id == phone.id)
    }

    @Test func onlyTheOwnerCanReuseTheReservation() throws {
        var ledger = RunLedger(devices: [phone])
        let second = AgentSession(link: owner.link, agent: "claude", key: "two", project: "Demo")
        ledger.limits.minimumGB = Int.max
        let run = try claim(.attach(nil), &ledger)
        #expect(run.trackingSession == owner.id && run.sessionBoot == true)
        #expect(run.phase == .building)
        #expect(throws: RunProblem.self) { try claim(.attach(nil), &ledger) }
        ledger.runs[0].phase = .running
        let again = try claim(.attach(nil), &ledger)
        #expect(again.id == run.id)
        #expect(try claim(.requireOwned(phone.id.uuidString), &ledger).id == run.id)
        let waiting = try claim(.attach(nil), &ledger, as: second)
        #expect(waiting.waitingForBoot && waiting.device == nil && waiting.trackingSession == second.id)
        #expect(throws: RunProblem.self) { try claim(.requireOwned(phone.id.uuidString), &ledger, as: second) }
        #expect(ledger.runs.count == 2 && ledger.simulatorCount == 1)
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
        var hooks = [String: Any]()
        for name in SessionLink.originalEvents {
            var group = SessionLink.group(name, command: link.command(agent))
            if name == "PreToolUse" || name == "PostToolUse" {
                group["matcher"] = SessionLink.baseMatcher
                group["hooks"] = SessionLink.group("PostToolUse", command: link.command(agent))["hooks"]
            }
            hooks[name] = [group]
        }
        let old = String(decoding: try JSONSerialization.data(withJSONObject: ["hooks": hooks]), as: UTF8.self)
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
