#if os(macOS)
import Foundation

/// The one Claude Code permission rule Redline offers to add: it lets Claude Code run
/// `redline update` with no prompt, in auto mode too, so an agent can keep Redline up to date.
///
/// Setup asks once, in a terminal, and adds the rule only when the person says yes. Run without a
/// terminal, as by an agent, it only says how to add it: the person grants it, never an agent.
/// `redline remove` takes it out.
enum UpdatePermission {
    /// The rule.
    ///
    /// With no `*`, Claude Code matches it to exactly the command `redline update`.
    static let rule = "Bash(redline update)"

    /// Where the person's answer is kept, so setup asks once.
    ///
    /// Outside Redline's data folder, which setup must not create while an earlier version's folder
    /// may still move there.
    static let defaultsDomain = "com.agentredline.setup"
    static let askedKey = "askedToAllowUpdates"

    /// Claude Code's user settings file: `settings.json` in `CLAUDE_CONFIG_DIR` when it is set,
    /// otherwise in `~/.claude`.
    static func settingsFile(in environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let folder = environment["CLAUDE_CONFIG_DIR"], folder.hasPrefix("/") {
            return URL(filePath: folder, directoryHint: .isDirectory).appending(path: "settings.json")
        }
        return AgentSettings.homeDirectory(in: environment).appending(path: ".claude/settings.json")
    }

    /// True when the settings allow the rule.
    static func isAllowed(in settings: [String: Any]) -> Bool {
        ((settings["permissions"] as? [String: Any])?["allow"] as? [Any])?.contains { $0 as? String == rule } == true
    }

    /// The settings with the rule added to `permissions.allow`, and everything else as it was.
    static func adding(to settings: [String: Any]) -> [String: Any] {
        guard !isAllowed(in: settings) else { return settings }
        var settings = settings
        var permissions = settings["permissions"] as? [String: Any] ?? [:]
        permissions["allow"] = (permissions["allow"] as? [Any] ?? []) + [rule]
        settings["permissions"] = permissions
        return settings
    }

    /// The settings without the rule; an `allow` list or `permissions` left empty goes too.
    static func removing(from settings: [String: Any]) -> [String: Any] {
        guard var permissions = settings["permissions"] as? [String: Any],
            let allow = permissions["allow"] as? [Any], isAllowed(in: settings)
        else { return settings }
        var settings = settings
        let kept = allow.filter { $0 as? String != rule }
        permissions["allow"] = kept.isEmpty ? nil : kept
        settings["permissions"] = permissions.isEmpty ? nil : permissions
        return settings
    }

    /// True when the settings file allows the rule; false when it doesn't, or can't be read.
    static func isAllowed(inFile file: URL = settingsFile()) -> Bool {
        guard let data = try? StoredFile.read(file),
            let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return isAllowed(in: settings)
    }

    /// For setup, when Claude Code is used on this Mac: offers the rule.
    ///
    /// When `isAsking`, asks once whether to add the rule, and adds it on yes. Without asking, says
    /// how to add it. False when the settings file couldn't be updated.
    static func offer(isAsking: Bool) -> Bool {
        let file = settingsFile()
        if isAllowed(inFile: file) {
            print("Claude Code: can run redline update without asking (\(rule) in \(file.path)).")
            return true
        }
        let defaults = UserDefaults(suiteName: defaultsDomain)
        if defaults?.bool(forKey: askedKey) == true { return true }
        guard isAsking else {
            print(
                """
                Claude Code: to let it update Redline without asking each time, run redline setup in your terminal \
                and answer yes. It adds one permission rule, \(rule), to \(file.path).
                """
            )
            return true
        }
        print(
            """
            Let Claude Code run redline update without asking you each time? This adds one permission rule, \
            \(rule), to \(file.path), and nothing else. [y/N]
            """,
            terminator: " "
        )
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else {
            defaults?.set(true, forKey: askedKey)
            print("Claude Code: left as it was. Claude Code asks you before it runs redline update.")
            return true
        }
        // A yes is kept only once the rule is in, so a failed write asks again at the next setup.
        do {
            try AgentSettings.update(file) { adding(to: $0) }
            defaults?.set(true, forKey: askedKey)
            print("Claude Code: added \(rule) to \(file.path).")
            return true
        } catch {
            print("Claude Code: couldn't update \(file.path): \(error.localizedDescription)")
            return false
        }
    }

    /// For remove: takes the rule out of Claude Code's settings and forgets the answer.
    ///
    /// False when the settings file couldn't be updated.
    static func remove() -> Bool {
        UserDefaults(suiteName: defaultsDomain)?.removeObject(forKey: askedKey)
        let file = settingsFile()
        guard isAllowed(inFile: file) else { return true }
        do {
            try AgentSettings.update(file) { removing(from: $0) }
            print("Claude Code: removed \(rule) from \(file.path)")
            return true
        } catch {
            print("Claude Code: couldn't update \(file.path): \(error.localizedDescription)")
            return false
        }
    }
}
#endif
