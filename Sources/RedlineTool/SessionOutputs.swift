#if os(macOS)
import Darwin
import Foundation

extension AgentSession {
    /// Check that each destination is missing before the tool starts.
    mutating func beginOutputs(for event: SessionEvent, call: String) {
        guard (createdOutputs?.count ?? 0) < 256, (pendingOutputs?.count ?? 0) < 32 else { return }
        let paths = event.outputPaths.map(FileStamp.physicalPath).filter { path in
            var info = stat()
            return lstat(path, &info) != 0 && errno == ENOENT
        }
        guard !paths.isEmpty else { return }
        if pendingOutputs == nil { pendingOutputs = [:] }
        pendingOutputs?[call] = paths
    }

    mutating func finishOutputs(for event: SessionEvent, call: String) {
        guard let paths = pendingOutputs?.removeValue(forKey: call), event.hookEventName == "PostToolUse" else {
            return
        }
        let reported = Set(event.outputPaths.map(FileStamp.physicalPath))
        for path in paths where reported.contains(path) {
            guard (createdOutputs?.count ?? 0) < 256 else { break }
            guard let stamp = try? FileStamp(URL(filePath: path)),
                !stamp.isDirectory || event.toolName == "Bash"
            else { continue }
            if createdOutputs == nil { createdOutputs = [:] }
            createdOutputs?[path] = stamp
        }
    }
}

extension SessionEvent {
    /// Extract literal destinations without evaluating scripts or saving commands.
    var outputPaths: [String] {
        guard toolName == "Bash" else {
            if toolName == "apply_patch", let patch = toolInput?.command, let cwd, cwd.hasPrefix("/") {
                let base = URL(filePath: cwd, directoryHint: .isDirectory)
                let prefix = "*** Add File: "
                return patch.split(separator: "\n").lazy.filter { $0.hasPrefix(prefix) }.prefix(256).compactMap {
                    let file = String($0.dropFirst(prefix.count))
                    guard !file.isEmpty, file.utf8.count <= 1024, !file.contains("\0") else { return nil }
                    return URL(filePath: file, relativeTo: base).standardizedFileURL.path
                }
            }
            return toolName == "Write" ? edits : []
        }
        guard let command = toolInput?.command, command.utf8.count <= 4096,
            let cwd, cwd.hasPrefix("/"), toolInput?.background != true,
            command.allSatisfy({ $0.isLetter || $0.isNumber || " -_./:=>,+@".contains($0) })
        else { return [] }
        let words = command.split(separator: " ").map(String.init)
        guard let tool = words.first else { return [] }
        let base = URL(filePath: cwd, directoryHint: .isDirectory).standardizedFileURL
        var targets = [String]()
        if ["mkdir", "touch"].contains(tool) {
            targets = words.dropFirst().filter { !$0.hasPrefix("-") && !$0.contains(">") }
        }
        for (flag, path) in zip(words, words.dropFirst())
        where
            [">", ">>", "-o", "--output", "-derivedDataPath", "-resultBundlePath"].contains(flag)
        {
            targets.append(path)
        }
        return targets.prefix(32).compactMap { name in
            guard !name.hasPrefix("-"), name.utf8.count <= 1024 else { return nil }
            // A new directory must have the same key before and after it exists.
            let path = URL(filePath: name, directoryHint: .notDirectory, relativeTo: base)
                .absoluteURL.standardizedFileURL.path
            guard path.hasPrefix(base.path + "/") || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/")
            else { return nil }
            return path
        }
    }
}
#endif
