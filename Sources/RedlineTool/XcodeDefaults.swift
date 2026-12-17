#if os(macOS)
import Foundation

/// XcodeBuildMCP keeps the target in the active profile instead of the boot arguments.
///
/// Store only the device identifier returned by the server, never its paths or environment.
enum XcodeDefaults {
    static let tools = [
        "session_set_defaults", "session_show_defaults", "session_use_defaults_profile", "session_clear_defaults",
    ].map { SimulatorIntent.xcode + $0 }

    static func device(in input: Data, tool: String) -> UUID? {
        guard tool != SimulatorIntent.xcode + "session_clear_defaults",
            let body = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
            let reply = body["tool_response"] as? [String: Any],
            reply["isError"] as? Bool != true,
            let content = reply["content"] as? [[String: Any]], content.count == 1,
            let text = content.first?["text"] as? String, text.utf8.count <= 131072
        else { return nil }
        let json: Substring
        switch tool {
        case SimulatorIntent.xcode + "session_show_defaults":
            json = text[...]
        case SimulatorIntent.xcode + "session_set_defaults":
            guard text.hasPrefix("Defaults updated:\n") else { return nil }
            json = text.dropFirst("Defaults updated:\n".count)
        case SimulatorIntent.xcode + "session_use_defaults_profile":
            let lines = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            guard lines.count == 3, lines[0].hasPrefix("Active defaults profile: "),
                lines[1].hasPrefix("Known profiles: "), lines[2].hasPrefix("Current defaults: ")
            else { return nil }
            json = lines[2].dropFirst("Current defaults: ".count)
        default: return nil
        }
        // The pretty-printed object can be followed by notices. Ignore them.
        let end = json.range(of: "\n}")?.upperBound ?? json.endIndex
        guard let values = try? JSONSerialization.jsonObject(with: Data(json[..<end].utf8)) as? [String: Any],
            let id = values["simulatorId"] as? String
        else { return nil }
        return UUID(uuidString: id)
    }
}

extension RunStore {
    func recordDefaults(_ event: SessionEvent, input: Data, agent: Agent, link: UUID) throws {
        guard let tool = event.toolName, XcodeDefaults.tools.contains(tool) else { return }
        let device = event.hookEventName == "PostToolUse" ? XcodeDefaults.device(in: input, tool: tool) : nil
        try changeSessions { log, _ in
            guard log.links[agent.rawValue]?.id == link,
                let index = log.sessions.firstIndex(where: {
                    $0.link == link && $0.key == event.sessionID && $0.agent == agent.rawValue && !$0.ended
                        && !$0.interrupted
                })
            else { return }
            var session = log.sessions[index]
            session.observe(event, agent: agent)
            session.xcodeDevice = nil
            defer { log.sessions[index] = session }
            guard event.agentID == nil, let id = event.toolUseID, !id.isEmpty, id.utf8.count <= 256
            else {
                session.xcodeCall = nil
                return
            }
            let token = tool + ":" + id
            log.links[agent.rawValue]?.record(event.hookEventName)
            switch event.hookEventName {
            case "PreToolUse":
                session.xcodeCall = session.xcodeCall == nil ? token : nil
            case "PostToolUseFailure":
                if session.xcodeCall == token { session.xcodeCall = nil }
            case "PostToolUse":
                if session.xcodeCall == token { session.xcodeDevice = device }
                session.xcodeCall = nil
            default: break
            }
        }
    }
}
#endif
