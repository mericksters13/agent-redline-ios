#if os(macOS)
import Darwin
import Foundation

/// A hook can govern calls the client sends it.
///
/// Never adopt an external simulator.
enum SimulatorIntent: Equatable {
    case attach(String?)
    case boot(String?)
    case requireOwned(String?)
    case block

    static let control = "mcp__Claude_Code_iOS_Simulator__control"
    static let xcode = "mcp__XcodeBuildMCP__"
    static let xcodeStarts = [
        "boot_sim", "open_sim", "build_run_sim", "test_sim", "launch_app_sim", "launch_app_logs_sim",
    ]
    static let previousTools = ([control] + xcodeStarts.map { xcode + $0 }).joined(separator: "|")
    static let tools = ([previousTools, xcode + "install_app_sim"] + XcodeDefaults.tools).joined(separator: "|")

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
        if tool.hasPrefix(xcode),
            xcodeStarts.contains(String(tool.dropFirst(xcode.count))) || tool == xcode + "install_app_sim"
        {
            if tool == xcode + "boot_sim" { return .boot(event.toolInput?.simulatorId) }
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
        cpu: Int?,
        memory: Bool
    ) throws -> (SimulatorRun, ManagedSimulator, Bool) {
        let target: String?
        switch intent {
        case .block: throw RunProblem("Redline blocked a simulator command it cannot safely route.")
        case .attach(let device): target = device
        case .boot(let device):
            guard let device else {
                throw RunProblem("Run session_show_defaults to confirm the active simulator, then retry boot_sim.")
            }
            target = device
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
                if target == nil && existing.phase == .isolated { continue }
                guard existing.phase == .running else { throw RunProblem("The reserved simulator is not ready.") }
                return (existing, device, false)
            }
        }
        if case .requireOwned = intent {
            throw RunProblem("Redline blocked access to a simulator outside this session.")
        }
        guard let device = candidates.first(where: { ledger.occupant($0.id) == nil }) ?? candidates.first else {
            throw RunProblem("No matching Redline simulator. Check Simulators. Personal devices stay untouched.")
        }
        guard !device.profile.isWatch else { throw RunProblem("A watch requires a paired run.") }
        let pinned = target == device.name || target.flatMap { UUID(uuidString: $0) } == device.id
        let preferred = pinned ? device.id : nil
        if let waiting = ledger.runs.first(where: { run in
            guard run.waitingForBoot, run.trackingSession == owner.id else { return false }
            if target == nil { return run.requestedAnyPhone == true }
            return run.requestedAnyPhone != true && run.request.profile == device.profile
                && run.requestedDevice == preferred
        }) {
            return (waiting, device, false)
        }
        // CPU spikes are transient. A full pool reports the occupied slots first.
        let pressure = ledger.limits.pauseReason(cpu: cpu, memory: memory)
        if let pressure, memory || cpu == nil { throw RunProblem(pressure) }
        let full = ledger.simulatorCount >= ledger.limits.parallel
        let request = RunRequest(
            key: UUID().uuidString,
            session: String(owner.id.uuidString.prefix(8)),
            agent: agent.name,
            task: "Open " + device.profile.modelName,
            project: owner.project,
            scheme: "Simulator",
            profile: device.profile
        )
        var run = try ledger.claim(
            request,
            pressure: full ? nil : pressure,
            preferredDevice: device.id,
            sessionBoot: true
        )
        run.trackingSession = owner.id
        run.requestedDevice = preferred
        run.requestedAnyPhone = target == nil
        ledger.runs[try ledger.index(run.id)] = run
        return (run, device, run.phase == .building)
    }

    enum SimulatorStart {
        case ready(UUID)
        case waiting(SimulatorRun)
    }

    func reserveSimulator(_ intent: SimulatorIntent, event: SessionEvent, agent: Agent, link: UUID) throws
        -> SimulatorStart
    {
        // Passive controls cannot allocate a slot and do not need a CPU sample.
        let cpu: Int?
        if case .requireOwned = intent { cpu = nil } else { cpu = Self.cpuLoad() }
        let (run, device, start) = try change { ledger in
            let owner = try simulatorOwner(event, agent: agent, link: link)
            let resolved: SimulatorIntent
            switch intent {
            case .boot(nil):
                resolved = .boot(owner.xcodeDevice?.uuidString)
            case .requireOwned(nil) where event.toolName?.hasPrefix(SimulatorIntent.xcode) == true:
                resolved = .requireOwned(owner.xcodeDevice?.uuidString)
            default: resolved = intent
            }
            return try claimSimulator(
                resolved,
                owner: owner,
                agent: agent,
                ledger: &ledger,
                cpu: cpu,
                memory: memoryWarning
            )
        }
        if run.waitingForBoot { return .waiting(run) }
        return try completeBoot(run, device: device, start: start, cpu: cpu)
    }

    func completeBoot(_ run: SimulatorRun, device: ManagedSimulator, start: Bool, cpu: Int?) throws -> SimulatorStart {
        let xcode = RunXcode(store: self)
        do {
            if start {
                let before = try xcode.inventory()
                try before.checkPairs([device], expected: nil)
                guard try before.ready(device) else { throw RunProblem("The simulator changed outside Redline.") }
                let ready = try change { ledger in
                    let i = try ledger.index(run.id)
                    guard try ledger.reservation(run.id, phase: .building) == [device],
                        ledger.runs[i].worker == getpid()
                    else { throw RunProblem("The simulator reservation changed.") }
                    guard try activeSessions().ownsBoot(run) else {
                        ledger.runs[i].phase = .cancelled
                        ledger.runs[i].device = nil
                        ledger.runs[i].worker = nil
                        return false
                    }
                    let reason =
                        ledger.simulatorCount > ledger.limits.parallel
                        ? "Waiting for simulator capacity."
                        : ledger.limits.pauseReason(cpu: cpu, memory: memoryWarning)
                    if let reason {
                        ledger.runs[i].phase = .queued
                        ledger.runs[i].reason = reason
                        ledger.runs[i].device = nil
                        ledger.runs[i].worker = nil
                        return false
                    }
                    return true
                }
                guard ready else {
                    let state = try read()
                    if try state.runs[state.index(run.id)].phase == .cancelled {
                        if let owner = run.trackingSession { try? resumeCleanup(for: owner) }
                        throw RunProblem("The session ended before the simulator could start.")
                    }
                    return .waiting(try state.runs[state.index(run.id)])
                }
                try prepare(run.id)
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
                    try activeSessions().ownsBoot(run)
                else { throw RunProblem("Redline no longer owns this request.") }
                if start {
                    ledger.runs[i].bootedAt = Date.now.timeIntervalSince1970
                    ledger.runs[i].phase = .running
                    ledger.runs[i].worker = nil
                }
                return .ready(device.id)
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
            log.links[log.sessions[i].agent]?.record("PreToolUse")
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
        let reserved: SimulatorStart
        do {
            // A suppressed start has no PostToolUse. Record it before taking a CPU sample.
            try changeSessions { log, _ in
                guard
                    let i = log.sessions.firstIndex(where: {
                        $0.link == link && $0.key == event.sessionID && !$0.ended && !$0.interrupted
                    })
                else { return }
                log.sessions[i].observe(event, agent: agent)
            }
            guard intent != .block else { throw RunProblem("Unsupported simulator start.") }
            reserved = try reserveSimulator(intent, event: event, agent: agent, link: link)
        } catch {
            var message = (error as? RunProblem)?.message ?? "Cannot verify the simulator reservation."
            let summary = message
            if (intent == .block && event.toolInput?.command?.contains("xcodebuild") == true)
                || event.toolName == SimulatorIntent.xcode + "test_sim"
            {
                message +=
                    " Use redline verify test Target/Suite --prefer simulator. "
                    + "Use --require simulator for a simulator-specific check."
            }
            if event.toolName == SimulatorIntent.xcode + "boot_sim",
                message.hasPrefix("No matching Redline simulator")
                    || message == "The simulator changed outside Redline.",
                let ledger = try? read(), let inventory = try? RunXcode(store: self).inventory()
            {
                let choices = ledger.devices.filter { device in
                    guard !device.profile.isWatch, ledger.occupant(device.id) == nil,
                        (try? inventory.ready(device)) == true
                    else { return false }
                    do {
                        try inventory.checkPairs([device], expected: nil)
                        return true
                    } catch { return false }
                }.prefix(12).map { $0.profile.label + " " + $0.id.uuidString }
                if !choices.isEmpty {
                    message +=
                        " Use session_set_defaults with a matching managed simulatorId, verify with session_show_defaults, then retry boot_sim. Available models: "
                        + choices.joined(separator: ", ")
                }
            }
            // A later control request (for example a screenshot) must not replace
            // the reason a launch was denied, or mark a successful boot as blocked.
            switch intent {
            case .attach, .boot, .block: recordSimulatorBlock(summary, event: event, link: link)
            case .requireOwned:
                if event.toolName != SimulatorIntent.control {
                    recordSimulatorBlock(message, event: event, link: link)
                }
            }
            return try Self.stopOriginal("Redline stopped the simulator request. " + message)
        }
        if case .requireOwned = intent {
            // Allowed actions such as test_sim keep their pending call until completion.
            try receive(event, agent: agent, connection: link)
            return Data()
        }
        recordSimulatorBlock(nil, event: event, link: link)
        switch reserved {
        case .waiting(let run):
            let reason = run.reason ?? "Waiting for a simulator."
            return try Self.stopOriginal(
                "Redline queued this simulator start. \(reason) Run \(run.id.uuidString). "
                    + "Keep the chat and Redline open. Redline starts the device automatically when a slot is free and the Mac meets the limits. "
                    + "Check redline sim status. No retry is needed."
            )
        case .ready(let id):
            // Forwarding the original command could launch a second device.
            return try Self.stopOriginal(
                "Redline started the simulator for this session. Device \(id.uuidString) is booted and reserved. "
                    + "Redline suppressed the original tool call. No second launch is needed."
            )
        }
    }

    func canReleaseBoot(_ run: SimulatorRun, log: SessionLog, idleAt: Date? = nil) -> Bool {
        guard run.sessionBoot == true, run.phase == .running,
            let owner = log.sessions.first(where: { $0.id == run.trackingSession }),
            log.sessions.count(where: { $0.id == owner.id }) == 1,
            !owner.interrupted, owner.pending.isEmpty, owner.xcodeCall == nil, owner.activity?.busy != true,
            log.links[owner.agent]?.id == owner.link,
            !log.sessions.contains(where: {
                $0.id != owner.id && $0.link == owner.link && $0.key == owner.key && !$0.ended && !$0.interrupted
            })
        else { return false }
        if owner.ended { return owner.waitingForRelease == true }
        guard let idleAt else { return false }
        return owner.idleForReset(run, now: idleAt)
    }

    /// Check trust outside the pool lock and only for expired reservations.
    ///
    /// Release rechecks ownership, outstanding work and the cutoff under the lock.
    func finishSessionBoots(
        now: Date = .now,
        connected: (Agent, SessionLink) -> Bool = { agent, link in
            link.installed(agent, in: link.settingsFile(for: agent))
                && (agent != .codex || CodexHookCheck.check(link) == nil)
        },
        reset: (([ManagedSimulator], UUID) throws -> Void)? = nil
    ) throws {
        let candidates = try change { ledger -> [(UUID, Agent, SessionLink, Bool)] in
            guard ledger.runs.contains(where: { $0.sessionBoot == true && $0.phase == .running }) else { return [] }
            let log = try activeSessions()
            return ledger.runs.compactMap { run in
                guard canReleaseBoot(run, log: log, idleAt: now),
                    let owner = log.sessions.first(where: { $0.id == run.trackingSession }),
                    let agent = Agent(rawValue: owner.agent), let link = log.links[owner.agent]
                else { return nil }
                return (run.id, agent, link, !owner.ended)
            }
        }
        var checks = [UUID: Bool]()
        for (id, agent, link, idle) in candidates {
            if idle {
                if checks[link.id] == nil { checks[link.id] = connected(agent, link) }
                guard checks[link.id] == true else { continue }
            }
            _ = try? release(
                id,
                phase: .running,
                automatic: true,
                idleAt: idle ? now : nil,
                reset: reset ?? RunXcode(store: self).reset
            )
        }
    }
}
#endif
