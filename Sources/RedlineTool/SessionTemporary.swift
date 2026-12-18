#if os(macOS)
import Darwin
import Foundation

/// A directory created by this Mac tool, never a path supplied by a chat.
///
/// Keep a separate directory for each call, including simultaneous calls in one session.
struct SessionTemporary: Codable, Equatable {
    let id: UUID
    let directory: FileStamp
    var files: [String: FileStamp] = [:]

    var folder: URL { Self.url(id) }

    private static func url(_ id: UUID) -> URL {
        URL(filePath: "/private/tmp", directoryHint: .isDirectory)
            .appending(component: "redline-" + id.uuidString, directoryHint: .isDirectory)
    }

    static func create() throws -> Self {
        let id = UUID()
        let path = url(id)
        guard mkdir(path.path, 0o700) == 0 else { throw RunProblem("Cannot create a private temporary folder.") }
        return try Self(id: id, directory: FileStamp(path))
    }

    private var original: Bool {
        guard let now = try? FileStamp(folder) else { return false }
        return now.isDirectory && now.device == directory.device && now.inode == directory.inode
    }

    /// Record only files present when the matching tool returns.
    ///
    /// Late writes stay unregistered.
    mutating func capture(limit: Int) {
        guard limit > 0, original,
            let entries = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [],
                options: [.skipsSubdirectoryDescendants]
            )
        else { return }
        var visited = 0
        for case let entry as URL in entries {
            visited += 1
            guard visited <= limit else { break }
            let name = entry.lastPathComponent
            guard !name.isEmpty, name.utf8.count <= 255,
                let stamp = try? FileStamp(folder.appending(component: name)), !stamp.isDirectory
            else { continue }
            files[name] = stamp
        }
    }

    mutating func clean(while permitted: () -> Bool) -> Int {
        guard original else { return 0 }
        let before = files.count
        for (name, stamp) in files {
            guard permitted() else { break }
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
                stamp.removeIfUnchanged(folder.appending(component: name))
            else { continue }
            files[name] = nil
        }
        if files.isEmpty && original { _ = rmdir(folder.path) }
        return before - files.count
    }
}

extension SessionEvent {
    /// Keep the working directory, arguments and the agent's existing shell intact.
    ///
    /// A prefix on a compound command could affect a different program or persist in the shell.
    var temporaryCommand: String? {
        guard hookEventName == "PreToolUse", toolName == "Bash", agentID == nil,
            let command = toolInput?.command, toolInput?.background != true,
            command.utf8.count <= 4096, !command.contains("TMPDIR="),
            command.utf8.allSatisfy({ b in
                (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
                    || " -_./:=,+@".utf8.contains(b)
            }),
            let first = command.split(separator: " ").first,
            ["mktemp", "swift", "swiftc", "xcodebuild", "xcrun", "python3", "node"].contains(String(first))
        else { return nil }
        return command
    }

    static func reply(_ command: String, input: Data, agent: Agent) throws -> Data {
        var update: [String: Any] = ["command": command]
        if agent == .claude {
            let json = try JSONSerialization.jsonObject(with: input) as? [String: Any]
            update = json?["tool_input"] as? [String: Any] ?? [:]
            update["command"] = command
        }
        var output: [String: Any] = ["hookEventName": "PreToolUse", "updatedInput": update]
        // Codex requires this for a PreToolUse replacement. Never answer PermissionRequest.
        if agent == .codex { output["permissionDecision"] = "allow" }
        return try JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output])
    }
}
#endif
