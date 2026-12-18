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
    var claudeFolder: String?

    static func isClaudeProfile(_ folder: URL) -> Bool {
        let directory = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory?.isDirectory == true, directory?.isSymbolicLink != true else { return false }
        return [".claude.json", "settings.json"].contains { name in
            let file = folder.appending(path: name)
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
    }

    func settingsFile(for agent: Agent) -> URL {
        if agent == .claude, let claudeFolder {
            return URL(filePath: claudeFolder, directoryHint: .isDirectory).appending(path: "settings.json")
        }
        return AgentSettings.fileURL(for: agent)
    }
    var received: Set<String>?
    var lastFailure: ClaudeFailure?

    func command(_ agent: Agent) -> String {
        "'\(executable.replacing("'", with: "'\\''"))' session-hook \(agent.rawValue) \(id.uuidString)"
    }

    mutating func record(_ name: String) {
        if received == nil { received = [] }
        received?.insert(name)
    }

    static let events = ["SessionStart", "PreToolUse", "PostToolUse", "UserPromptSubmit", "Stop", "SessionEnd"]
    static let originalEvents = ["SessionStart", "PreToolUse", "PostToolUse", "SessionEnd"]

    static func installedEvents(_ agent: Agent) -> [String] {
        events + ["SubagentStart", "SubagentStop", "Interrupt"]
            + (agent == .claude ? ["StopFailure", "PostToolUseFailure"] : [])
    }

    static let baseMatcher = "^(Bash|Write|Edit|MultiEdit|apply_patch)$"
    private static func oldMatcher(_ event: String) -> String? {
        if event == "PreToolUse" { return "^(Bash|Write|Edit|MultiEdit|apply_patch|\(SimulatorIntent.tools))$" }
        if event == "PostToolUse" {
            return "^(Bash|Write|Edit|MultiEdit|apply_patch|\(XcodeDefaults.tools.joined(separator: "|")))$"
        }
        return nil
    }

    func installed(_ agent: Agent, in file: URL) -> Bool {
        ConnectionHealth.installation(self, agent: agent, file: file) == nil
    }

    /// Upgrade intact Redline groups only.
    func upgradeSimulatorMatcher(_ agent: Agent, file: URL) throws {
        guard !installed(agent, in: file),
            (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: file.deletingLastPathComponent().path)) == nil
        else { return }
        try AgentSettings.update(file) { source in
            guard source["disableAllHooks"] as? Bool != true,
                var events = source["hooks"] as? [String: Any]
            else { return source }
            for event in Self.originalEvents {
                guard var entries = events[event] as? [[String: Any]] else { return source }
                let own = entries.indices.filter { i in
                    let items = entries[i]["hooks"] as? [[String: Any]] ?? []
                    return items.contains { $0["command"] as? String == command(agent) }
                }
                guard own.count == 1, let i = own.first else { return source }
                let current = Self.group(event, command: command(agent))
                if NSDictionary(dictionary: current).isEqual(to: entries[i]) { continue }
                var previous = current
                previous["matcher"] = Self.oldMatcher(event)
                if NSDictionary(dictionary: previous).isEqual(to: entries[i]) {
                    entries[i] = current
                    events[event] = entries
                    continue
                }
                if event == "PreToolUse" {
                    previous["matcher"] = Self.baseMatcher.replacing(
                        ")$",
                        with: "|" + SimulatorIntent.previousTools + ")$"
                    )
                    if !NSDictionary(dictionary: previous).isEqual(to: entries[i]) {
                        previous["matcher"] = Self.baseMatcher
                        previous["hooks"] = Self.group("PostToolUse", command: command(agent))["hooks"]
                    }
                } else if event == "PostToolUse" {
                    previous["matcher"] = Self.baseMatcher
                }
                guard NSDictionary(dictionary: previous).isEqual(to: entries[i]) else { return source }
                entries[i] = Self.group(event, command: command(agent))
                events[event] = entries
            }
            for name in Self.installedEvents(agent) where !Self.originalEvents.contains(name) {
                var groups = events[name] as? [[String: Any]] ?? []
                guard events[name] == nil || events[name] is [[String: Any]] else { return source }
                let own = groups.filter { entry in
                    let items = entry["hooks"] as? [[String: Any]] ?? []
                    return items.contains { $0["command"] as? String == command(agent) }
                }
                let group = Self.group(name, command: command(agent))
                if own.isEmpty {
                    groups.append(group)
                    events[name] = groups
                } else if own.count != 1 || !NSDictionary(dictionary: group).isEqual(to: own[0]) {
                    return source
                }
            }
            var result = source
            result["hooks"] = events
            return result
        }
    }

    static func timeout(_ event: String) -> Int {
        switch event {
        case "PreToolUse": 45
        case "SessionEnd", "Interrupt": 3
        default: 5
        }
    }

    static func group(_ event: String, command: String) -> [String: Any] {
        return [
            "hooks": [
                [
                    "type": "command", "command": command,
                    "timeout": timeout(event),
                    "statusMessage": "Redline session tracking",
                ]
            ]
        ]
    }

    static func update(_ agent: Agent, file: URL, old: SessionLink?, new: SessionLink?) throws {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: file.deletingLastPathComponent().path)) == nil
        else {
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
            for event in Self.installedEvents(agent) {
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
                    groups.append(group(event, command: new.command(agent)))
                }
                events[event] = groups.isEmpty ? nil : groups
            }
            settings["hooks"] = events.isEmpty ? nil : events
            return settings
        }
    }
}

extension RunStore {
    func setTracking(_ agent: Agent, executable: String?, file: URL, claudeFolder: String? = nil) throws {
        try changeSessions { state, ledger in
            let old = state.links[agent.rawValue]
            if old == nil && executable == nil { return }
            if let old, let claudeFolder, old.claudeFolder != claudeFolder {
                throw RunProblem("Disconnect the current Claude Code profile before choosing another.")
            }
            let folder = old?.claudeFolder ?? claudeFolder
            let target: URL
            if let folder {
                let directory = URL(filePath: folder, directoryHint: .isDirectory)
                guard agent == .claude, folder.hasPrefix("/"),
                    (try? FileManager.default.destinationOfSymbolicLink(atPath: folder)) == nil,
                    executable == nil || SessionLink.isClaudeProfile(directory)
                else { throw RunProblem("Choose an existing Claude Code configuration folder.") }
                target = directory.appending(path: "settings.json")
            } else {
                target = file
            }
            if let old, old.executable == executable, old.installed(agent, in: target) { return }
            let link = executable.map { location in
                // A repair replaces the link so late events cannot verify a different installation.
                SessionLink(executable: location, claudeFolder: folder)
            }
            if let executable, !FileManager.default.isExecutableFile(atPath: executable) {
                throw RunProblem("Redline cannot find its executable.")
            }
            try SessionLink.update(agent, file: target, old: old, new: link)
            state.links[agent.rawValue] = link
            for i in state.sessions.indices
            where state.sessions[i].link == old?.id
                && (!state.sessions[i].ended || state.sessions[i].waitingForRelease == true)
            {
                ledger.cancelBoots(for: state.sessions[i].id)
                state.sessions[i].interrupted = true
                state.sessions[i].waitingForRelease = false
            }
        }
    }
}
#endif
