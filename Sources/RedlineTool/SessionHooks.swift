#if os(macOS)
import Foundation

/// Each connection owns exactly one command.
///
/// A delayed event from a previous
/// connection cannot verify a new connection or finish one of its sessions.
struct SessionLink: Codable, Equatable {
    var id = UUID()
    let executable: String
    var verified = false

    func command(_ agent: Agent) -> String {
        "'\(executable.replacing("'", with: "'\\''"))' session-hook \(agent.rawValue) \(id.uuidString)"
    }

    static let events = ["SessionStart", "PreToolUse", "PostToolUse", "SessionEnd"]

    private static func matcher(_ event: String) -> String? {
        event.hasSuffix("ToolUse") ? "^(Bash|Write|Edit|MultiEdit|apply_patch)$" : nil
    }

    func installed(_ agent: Agent, in file: URL) -> Bool {
        guard let data = try? StoredFile.read(file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            json["disableAllHooks"] as? Bool != true,
            let hooks = json["hooks"] as? [String: Any]
        else { return false }
        return Self.events.allSatisfy { event in
            let entries = hooks[event] as? [[String: Any]] ?? []
            return entries.contains { entry in
                guard entry["matcher"] as? String == Self.matcher(event), let items = entry["hooks"] as? [[String: Any]]
                else { return false }
                return items.contains {
                    $0["type"] as? String == "command" && $0["command"] as? String == command(agent)
                }
            }
        }
    }

    static func update(_ agent: Agent, file: URL, old: SessionLink?, new: SessionLink?) throws {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
            throw RunProblem("The agent settings file is a symbolic link. Redline left it unchanged.")
        }
        try AgentSettings.update(file) { source in
            var settings = source
            if new != nil && settings["disableAllHooks"] as? Bool == true {
                throw RunProblem("\(agent.name) has disabled hooks. Review its settings before connecting.")
            }
            guard var events = (source["hooks"] ?? [String: Any]()) as? [String: Any] else {
                throw RunProblem("Cannot read \(agent.name) hooks. The settings did not change.")
            }
            for event in Self.events {
                guard var groups = (events[event] ?? []) as? [[String: Any]] else {
                    throw RunProblem("Cannot read \(agent.name) \(event) hooks. The settings did not change.")
                }
                if let old {
                    groups = groups.compactMap { group in
                        guard let items = group["hooks"] as? [Any] else { return group }
                        let kept = items.filter {
                            ($0 as? [String: Any])?["command"] as? String != old.command(agent)
                        }
                        guard kept.count != items.count else { return group }
                        guard !kept.isEmpty else { return nil }
                        var edited = group
                        edited["hooks"] = kept
                        return edited
                    }
                }
                if let new {
                    var group: [String: Any] = [
                        "hooks": [
                            [
                                "type": "command", "command": new.command(agent),
                                "timeout": event == "SessionEnd" ? 3 : 5, "statusMessage": "Redline session tracking",
                            ]
                        ]
                    ]
                    group["matcher"] = matcher(event)
                    groups.append(group)
                }
                events[event] = groups.isEmpty ? nil : groups
            }
            settings["hooks"] = events.isEmpty ? nil : events
            return settings
        }
    }
}

extension RunStore {
    func setTracking(_ agent: Agent, executable: String?, file: URL) throws {
        try changeSessions { state, _ in
            let old = state.links[agent.rawValue]
            if old == nil && executable == nil { return }
            let link = executable.map { location in
                if let old, old.executable == location, old.installed(agent, in: file) { return old }
                return SessionLink(executable: location)
            }
            if let executable, !FileManager.default.isExecutableFile(atPath: executable) {
                throw RunProblem("Redline cannot find its executable.")
            }
            if old == link { return }
            try SessionLink.update(agent, file: file, old: old, new: link)
            state.links[agent.rawValue] = link
            for i in state.sessions.indices
            where state.sessions[i].link == old?.id
                && (!state.sessions[i].ended || state.sessions[i].waitingForRelease == true)
            {
                state.sessions[i].interrupted = true
                state.sessions[i].waitingForRelease = false
            }
        }
    }
}
#endif
