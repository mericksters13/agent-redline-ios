#if os(macOS)
import Foundation

/// Ask Codex which exact hooks are trusted.
enum CodexHookCheck {
    static let request = """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"redline","version":"1.0"},"capabilities":{"experimentalApi":true}}}
        {"method":"initialized","params":{}}
        {"method":"hooks/list","id":2,"params":{"cwds":[]}}

        """

    static func response(_ data: Data) -> [String: Any]? {
        for line in data.split(separator: 10).reversed() {
            if let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                value["id"] as? Int == 2
            {
                return value
            }
        }
        return nil
    }

    static func check(_ link: SessionLink) -> ConnectionHealth? {
        guard let codex = AgentCommand.locate(.codex),
            let output = CommandOutput.run(
                codex,
                ["app-server", "--stdio"],
                timeout: 8,
                maximumBytes: 1_048_576,
                input: Data(request.utf8),
                directory: AgentSettings.homeDirectory(),
                complete: { $0.last == 10 && response($0) != nil }
            ),
            let reply = response(Data(output.utf8)),
            let result = reply["result"] as? [String: Any],
            let data = result["data"] as? [[String: Any]], data.count == 1,
            let hooks = data[0]["hooks"] as? [[String: Any]]
        else { return .unavailable }
        return trust(hooks, link: link)
    }

    static func trust(_ hooks: [[String: Any]], link: SessionLink) -> ConnectionHealth? {
        var disabled = [String]()
        var review = [String]()
        for name in SessionLink.installedEvents(.codex) {
            let matching = hooks.filter {
                ($0["eventName"] as? String)?.lowercased() == name.lowercased()
                    && $0["command"] as? String == link.command(.codex)
                    && ($0["matcher"] as? String ?? "").isEmpty
                    && $0["source"] as? String == "user"
            }
            guard matching.count == 1, let hook = matching.first else { return .unavailable }
            if hook["enabled"] as? Bool != true { disabled.append(name) }
            if hook["trustStatus"] as? String != "trusted" { review.append(name) }
        }
        if !disabled.isEmpty { return .inactive(disabled) }
        return review.isEmpty ? nil : .review(review)
    }
}
#endif
