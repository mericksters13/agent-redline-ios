#if os(macOS)
import Foundation

/// A quiet session is eligible only after a complete turn.
struct SimulatorActivity: Codable, Equatable {
    static let idleSeconds: TimeInterval = 30 * 60
    var lastEvent: TimeInterval
    var turn: String?
    var finishedTurn = false
    var children = Set<String>()
    var interrupted = false
    var background = false
    var uncertain = false

    var busy: Bool { turn != nil || !children.isEmpty || interrupted || background || uncertain }

    mutating func observe(_ event: SessionEvent, agent: Agent, now: TimeInterval) {
        lastEvent = now
        switch event.hookEventName {
        case "SessionStart":
            finishedTurn = false
        case "UserPromptSubmit" where event.agentID == nil:
            finishedTurn = false
            guard (event.turnID?.utf8.count ?? 0) <= 256 else {
                uncertain = true
                return
            }
            interrupted = false
            turn = event.turnID ?? ""
        case "SubagentStart", "SubagentStop":
            guard let id = event.agentID, !id.isEmpty, id.utf8.count <= 256 else {
                uncertain = true
                return
            }
            if event.hookEventName == "SubagentStart" {
                guard children.count < 512 else {
                    uncertain = true
                    return
                }
                children.insert(id)
            } else {
                children.remove(id)
                if agent == .claude { background = event.backgroundTasks?.isEmpty != true }
            }
        case "Stop" where event.agentID == nil:
            if let turn, turn != (event.turnID ?? "") { return }
            if agent == .claude { background = event.backgroundTasks?.isEmpty != true }
            if turn != nil {
                self.turn = nil
                finishedTurn = true
            }
        case "Interrupt", "StopFailure":
            if event.agentID == nil {
                interrupted = true
                turn = nil
                finishedTurn = false
            }
        case "PreToolUse", "PostToolUse":
            // Delegated Codex turns can start with a tool instead of UserPromptSubmit.
            // An empty turn belongs to a prompt without an ID. Keep it for its ID-less Stop.
            if agent == .codex, event.hookEventName == "PreToolUse", event.agentID == nil,
                !interrupted, turn != "", let id = event.turnID
            {
                guard !id.isEmpty, id.utf8.count <= 256, turn == nil || turn == id else {
                    uncertain = true
                    return
                }
                turn = id
                finishedTurn = false
            }
            if event.toolInput?.background == true
                || (event.toolName == "Bash" || event.toolName == "Agent") && event.response?.launched == true
            {
                background = true
            }
            if event.toolName == "Bash", let command = event.toolInput?.command {
                // A shell may return while an independent process still uses the device.
                let line = command.replacingOccurrences(of: "&&", with: "").replacingOccurrences(of: ">&", with: "")
                if line.contains("&") || command.contains("nohup ") || command.contains("disown") {
                    uncertain = true
                }
            }
        default: break
        }
    }
}

extension AgentSession {
    mutating func observe(_ event: SessionEvent, agent: Agent, now: Date = .now) {
        if activity == nil { activity = SimulatorActivity(lastEvent: now.timeIntervalSince1970) }
        activity?.observe(event, agent: agent, now: now.timeIntervalSince1970)
    }

    func idleForReset(_ run: SimulatorRun, now: Date) -> Bool {
        guard !ended, let activity, activity.finishedTurn, !activity.busy, let start = run.bootedAt else {
            return false
        }
        return now.timeIntervalSince1970 - max(start, activity.lastEvent) >= SimulatorActivity.idleSeconds
    }
}
#endif
