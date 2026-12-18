#if os(macOS)
import Foundation

/// Retain only the failure category to keep private messages out of the log.
enum ClaudeFailure: String, Codable {
    case billing, account, limit, service

    init(error: String?) {
        switch error {
        case "account_on_hold", "billing_error": self = .billing
        case "authentication_failed", "oauth_org_not_allowed", "cloud_credential_error": self = .account
        case "rate_limit": self = .limit
        default: self = .service
        }
    }

    var advice: String {
        switch self {
        case .billing: "Claude rejected the last request. Check your plan and billing, then send another message."
        case .account:
            "Claude could not use this account. Check your subscription, sign-in and organization access. Then retry."
        case .limit: "Claude reported a usage limit. Try again when it resets."
        case .service: "Claude could not finish the last request. Check the error in Claude Code and retry."
        }
    }
}

/// Check session hooks separately from report delivery.
enum ConnectionHealth: Equatable {
    case disconnected, checking, unavailable, disabled, unreadable, missingExecutable
    case repair([String])
    case review([String])
    case inactive([String])
    case failed(ClaudeFailure)
    case waiting([String])
    case ready

    var title: String {
        switch self {
        case .disconnected: "Not connected"
        case .checking: "Checking"
        case .review: "Review required"
        case .disabled, .inactive: "Hooks disabled"
        case .unavailable: "Cannot verify"
        case .unreadable, .missingExecutable, .repair: "Needs attention"
        case .waiting: "Awaiting activity"
        case .failed: "Request failed"
        case .ready: "Hooks verified"
        }
    }

    var needsRepair: Bool {
        switch self {
        case .repair, .missingExecutable: true
        default: false
        }
    }

    func guidance(_ agent: Agent) -> String {
        switch self {
        case .disconnected:
            return "Connect to check simulator starts and track session files."
        case .failed(let failure): return failure.advice
        case .checking:
            return "Checking which hooks Codex allows."
        case .unavailable:
            return "Could not check Codex trust. Check /hooks in the Codex CLI, then check again here."
        case .disabled:
            return "Enable hooks in \(agent.name) settings. Then start a new chat."
        case .unreadable:
            return "Redline can’t read \(agent.name) settings. Check the file and its permissions."
        case .missingExecutable:
            return "The hook points to a missing app. Repair the connection and start a new chat."
        case .repair(let names):
            return "Missing or changed hooks (\(names.joined(separator: ", "))). Repair the connection."
        case .inactive(let names):
            return "Enable \(names.joined(separator: ", ")) in Codex /hooks. Then start a new chat."
        case .review(let names):
            let which =
                names.count == SessionLink.installedEvents(.codex).count
                ? "all Redline session hooks" : "Redline’s " + names.joined(separator: ", ")
            return "Open /hooks in the Codex CLI. Review and trust \(which), then start a new chat."
        case .waiting(let names):
            let start =
                agent == .codex ? "Start a new Codex chat." : "Start a new Claude Code chat in a trusted project."
            if names.contains("SessionStart") { return "Hooks installed. " + start }
            if names == ["SessionEnd"] { return "Tool checks are active. End a session to verify the cleanup hook." }
            return
                "Waiting for \(names.joined(separator: ", ")). Run a shell command in a new chat, then close the session."
        case .ready:
            return "Redline received prompts, replies, tool calls and session events."
        }
    }

    static func installation(_ link: SessionLink, agent: Agent, file: URL) -> ConnectionHealth? {
        guard FileManager.default.isExecutableFile(atPath: link.executable) else { return .missingExecutable }
        guard FileManager.default.fileExists(atPath: file.path) else {
            return .repair(SessionLink.installedEvents(agent))
        }
        guard let bytes = try? StoredFile.read(file),
            let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { return .unreadable }
        guard json["disableAllHooks"] as? Bool != true else { return .disabled }
        let hooks = json["hooks"] as? [String: Any] ?? [:]
        let missing = SessionLink.installedEvents(agent).filter { event in
            let entries = hooks[event] as? [[String: Any]] ?? []
            let owned = entries.flatMap { entry -> [Bool] in
                let items = entry["hooks"] as? [[String: Any]] ?? []
                return items.filter { $0["command"] as? String == link.command(agent) }.map { item in
                    item["type"] as? String == "command" && item["async"] as? Bool != true
                        && entry["matcher"] == nil
                        && item["timeout"] as? Int == SessionLink.timeout(event)
                }
            }
            return owned != [true]
        }
        return missing.isEmpty ? nil : .repair(missing)
    }

    static func activity(_ link: SessionLink) -> ConnectionHealth {
        if let failure = link.lastFailure { return .failed(failure) }
        let missing = SessionLink.events.filter { link.received?.contains($0) != true }
        return missing.isEmpty ? .ready : .waiting(missing)
    }
}
#endif
