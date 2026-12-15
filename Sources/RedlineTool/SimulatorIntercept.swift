#if os(macOS)
import Darwin
import Foundation

/// A hook can govern calls the client sends it.
///
/// Never adopt an external simulator.
enum SimulatorIntent: Equatable {
    case attach(String?)
    case boot(String)
    case requireOwned(String?)
    case block

    static let control = "mcp__Claude_Code_iOS_Simulator__control"
    static let xcode = "mcp__XcodeBuildMCP__"
    static let xcodeStarts = [
        "boot_sim", "open_sim", "build_run_sim", "test_sim", "launch_app_sim", "launch_app_logs_sim",
    ]
    static let tools = ([control] + xcodeStarts.map { xcode + $0 }).joined(separator: "|")

    static func parse(_ event: SessionEvent) -> Self? {
        guard event.hookEventName == "PreToolUse", let tool = event.toolName else { return nil }
        if tool == control {
            guard let action = event.toolInput?.action else { return .block }
            switch action {
            case "attach": return .attach(event.toolInput?.device)
            case "list", "detach": return nil
            default: return .requireOwned(event.toolInput?.device)
            }
        }
        if tool.hasPrefix(xcode), xcodeStarts.contains(String(tool.dropFirst(xcode.count))) {
            // Never substitute a different device for an opaque server-side default.
            if tool == xcode + "boot_sim", let id = event.toolInput?.simulatorId { return .boot(id) }
            return .requireOwned(event.toolInput?.simulatorId)
        }
        guard tool == "Bash", let command = event.toolInput?.command else { return nil }
        guard command.contains("simctl") || command.contains("Simulator") || command.contains("xcodebuild")
        else { return nil }
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        let simple = command.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
                || " -_./\t".utf8.contains(b)
        }
        if simple && event.toolInput?.background != true {
            if words == ["open", "-a", "Simulator"] || words == ["/usr/bin/open", "-a", "Simulator"] {
                return .attach(nil)
            }
            var args = words[...]
            if let first = args.first, ["xcrun", "/usr/bin/xcrun"].contains(first) { args = args.dropFirst() }
            if args.count == 3, args.starts(with: ["simctl", "boot"]), let target = args.last {
                return .boot(target)
            }
        }
        // A compound command cannot be safely rewritten. Keep read-only simctl queries available.
        let tokens = command.split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        if tokens.contains("simctl")
            && (tokens.contains("boot") || tokens.contains("create") || tokens.contains("clone")
                || (tokens.contains("bootstatus") && tokens.contains("-b")))
        {
            return .block
        }
        if tokens.contains("open") && tokens.contains("Simulator") { return .block }
        if tokens.contains("xcodebuild")
            && (tokens.contains("Simulator") || tokens.contains("iphonesimulator")
                || tokens.contains("watchsimulator") || command.contains("id="))
            && (tokens.contains("test") || tokens.contains("test-without-building"))
        {
            return .block
        }
        return nil
    }
}

extension RunStore {
    /// The active connection and the session incarnation must both own the request.
    private func simulatorOwner(_ event: SessionEvent, agent: Agent, link: UUID) throws -> AgentSession {
        let log = try activeSessions()
        guard event.agentID == nil, !event.sessionID.isEmpty,
            log.links[agent.rawValue]?.id == link,
            let session = log.sessions.first(where: {
                $0.link == link && $0.key == event.sessionID && $0.agent == agent.rawValue
                    && !$0.ended && !$0.interrupted
            })
        else { throw RunProblem("Redline needs an active, connected session before opening a simulator.") }
        return session
    }

    /// Called under the pool lock.
    ///
    /// No simulator process is started until the claim is on disk.
    func claimSimulator(
        _ intent: SimulatorIntent,
        owner: AgentSession,
        agent: Agent,
        ledger: inout RunLedger,
        free: Int?,
        cpu: Int?,
        memory: Bool
    ) throws -> (SimulatorRun, ManagedSimulator, Bool) {
        let target: String?
        switch intent {
        case .block: throw RunProblem("Redline blocked a simulator command it cannot safely route.")
        case .attach(let device): target = device
        case .boot(let device): target = device
        case .requireOwned(let device):
            guard let device, UUID(uuidString: device) != nil else {
                throw RunProblem("Redline blocked a simulator tool with no explicit reserved device.")
            }
            target = device
        }
        let candidates = ledger.devices.filter { d in
            guard let target else { return d.profile.type.hasPrefix("iPhone-") }
            return UUID(uuidString: target) == d.id || target == d.name || target == d.profile.modelName
        }
        for device in candidates {
            if let existing = ledger.occupant(device.id), existing.trackingSession == owner.id {
                guard existing.phase == .running else { throw RunProblem("The reserved simulator is not ready.") }
                return (existing, device, false)
            }
        }
        if case .requireOwned = intent {
            throw RunProblem("Redline blocked access to a simulator outside this session.")
        }
        if let reason = ledger.limits.pauseReason(free: free, cpu: cpu, memory: memory) {
            throw RunProblem(reason)
        }
        guard let device = candidates.first(where: { ledger.occupant($0.id) == nil }) else {
            throw RunProblem(
                "No matching Redline simulator is free. Check Simulators. Personal devices stay untouched."
            )
        }
        guard !device.profile.isWatch else { throw RunProblem("A watch requires a paired run.") }
        let request = RunRequest(
            key: UUID().uuidString,
            session: String(owner.id.uuidString.prefix(8)),
            agent: agent.name,
            task: "Open " + device.profile.modelName,
            project: owner.project,
            scheme: "Simulator",
            profile: device.profile
        )
        var run = try ledger.claim(request, pressure: nil, preferredDevice: device.id)
        guard run.phase == .building, run.device == device.id else {
            throw RunProblem(run.reason ?? "No simulator slot is available.")
        }
        run.trackingSession = owner.id
        run.sessionBoot = true
        ledger.runs[try ledger.index(run.id)] = run
        return (run, device, true)
    }

    func reserveSimulator(_ intent: SimulatorIntent, event: SessionEvent, agent: Agent, link: UUID) throws -> UUID {
        let xcode = RunXcode(store: self)
        // Passive controls cannot allocate a slot and do not need a CPU sample.
        let cpu: Int?
        if case .requireOwned = intent { cpu = nil } else { cpu = Self.cpuLoad() }
        let (run, device, start) = try change { ledger in
            let owner = try simulatorOwner(event, agent: agent, link: link)
            return try claimSimulator(
                intent,
                owner: owner,
                agent: agent,
                ledger: &ledger,
                free: freeGB(),
                cpu: cpu,
                memory: memoryWarning
            )
        }
        do {
            if start {
                try prepare(run.id)
                let before = try xcode.inventory()
                try before.checkPairs([device], expected: nil)
                guard try before.ready(device) else { throw RunProblem("The simulator changed outside Redline.") }
                try change { ledger in
                    guard try ledger.reservation(run.id, phase: .building) == [device],
                        try simulatorOwner(event, agent: agent, link: link).id == run.trackingSession
                    else { throw RunProblem("The simulator reservation changed.") }
                    if let reason = ledger.limits.pauseReason(free: freeGB(), cpu: cpu, memory: memoryWarning) {
                        throw RunProblem(reason)
                    }
                }
                try xcode.simctl(["boot", device.id.uuidString])
            }
            let state = try xcode.inventory()
            try state.checkPairs(
                run.request.companion == nil ? [device] : try read().reservation(run.id, phase: .running),
                expected: run.pairID
            )
            guard try state.verified(device).state == "Booted" else { throw RunProblem("The simulator is not booted.") }
            return try change { ledger in
                let i = try ledger.index(run.id)
                guard try ledger.reservation(run.id, phase: start ? .building : .running).contains(device),
                    try simulatorOwner(event, agent: agent, link: link).id == run.trackingSession
                else { throw RunProblem("Redline no longer owns this request.") }
                if start {
                    ledger.runs[i].phase = .running
                    ledger.runs[i].worker = nil
                }
                return device.id
            }
        } catch {
            if start {
                try? change { ledger in
                    let i = try ledger.index(run.id)
                    guard ledger.runs[i].phase == .building, ledger.runs[i].worker == getpid() else { return }
                    ledger.runs[i].phase = .isolated
                    ledger.runs[i].worker = nil
                    ledger.runs[i].reason = error.localizedDescription
                }
            }
            throw error
        }
    }

    /// Do not persist arbitrary errors or command text in session history.
    private func recordSimulatorBlock(_ reason: String?, event: SessionEvent, link: UUID) {
        try? changeSessions { log, _ in
            guard
                let i = log.sessions.firstIndex(where: {
                    $0.link == link && $0.key == event.sessionID && !$0.ended && !$0.interrupted
                })
            else { return }
            log.sessions[i].simulatorBlock = reason
        }
    }

    static func stopOriginal(_ message: String) throws -> Data {
        let decision = [
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": message,
        ]
        return try JSONSerialization.data(withJSONObject: ["hookSpecificOutput": decision])
    }

    func simulatorReply(_ intent: SimulatorIntent, event: SessionEvent, agent: Agent, link: UUID) throws -> Data {
        let id: UUID
        do {
            guard intent != .block else { throw RunProblem("Unsupported simulator start.") }
            id = try reserveSimulator(intent, event: event, agent: agent, link: link)
        } catch {
            let message = (error as? RunProblem)?.message ?? "Cannot verify the simulator reservation."
            // A later control request (for example a screenshot) must not replace
            // the reason a launch was denied, or mark a successful boot as blocked.
            switch intent {
            case .attach, .boot, .block: recordSimulatorBlock(message, event: event, link: link)
            case .requireOwned:
                if event.toolName != SimulatorIntent.control {
                    recordSimulatorBlock(message, event: event, link: link)
                }
            }
            return try Self.stopOriginal("Redline stopped the simulator request. " + message)
        }
        if case .requireOwned = intent { return Data() }
        recordSimulatorBlock(nil, event: event, link: link)
        // The hook has already performed the boot. Forwarding the original command could
        // open another device or require an additional approval for a redundant launch.
        return try Self.stopOriginal(
            "Redline started the simulator for this session. Device \(id.uuidString) is booted and reserved. "
                + "Redline suppressed the original tool call. No second launch is needed."
        )
    }

    func canReleaseBoot(_ run: SimulatorRun, log: SessionLog) -> Bool {
        guard run.sessionBoot == true, run.phase == .running,
            let owner = log.sessions.first(where: { $0.id == run.trackingSession }),
            owner.ended, !owner.interrupted, owner.pending.isEmpty, owner.waitingForRelease == true,
            log.links[owner.agent]?.id == owner.link,
            !log.sessions.contains(where: {
                $0.link == owner.link && $0.key == owner.key && !$0.ended && !$0.interrupted
            })
        else { return false }
        return true
    }

    /// Only a normal session end releases these reservations.
    ///
    /// Existing app runs still use Finish run.
    func finishSessionBoots() throws {
        let ids = try change { ledger in
            guard ledger.runs.contains(where: { $0.sessionBoot == true && $0.phase == .running }) else {
                return [UUID]()
            }
            let log = try activeSessions()
            return ledger.runs.filter { canReleaseBoot($0, log: log) }.map(\.id)
        }
        for id in ids {
            _ = try? release(id, phase: .running, automatic: true, reset: RunXcode(store: self).reset)
        }
    }
}
#endif
