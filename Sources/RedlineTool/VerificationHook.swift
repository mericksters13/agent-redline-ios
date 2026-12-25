#if os(macOS)
import Foundation

/// Only replace a complete, literal foreground command.
///
/// A hook cannot see tools started inside another process.
enum VerificationHook: Equatable {
    case guidance
    case route(String)
    case deny

    static let instructions = """
        For iOS checks, use redline verify test Target/Suite. Add --project App.xcodeproj --scheme App if needed. \
        Redline tries Simless or a managed simulator first and switches only for compatible checks. \
        Use --prefer simulator to try the pool first and --require simulator for simulator-specific behavior. \
        For a registered screen, use redline verify render Fixture --png file.png. Use redline sim run for interactive simulator work. \
        Keep hardware checks on a physical device. Report the actual destination and any failed checks.
        """

    private static let commands = ["up", "render", "test", "act", "reload", "down"]
    private static let limits = [
        "SIMLESS_DISK_LIMIT_GB", "SIMLESS_HOST_IDLE_MINUTES", "SIMLESS_STANDBY_IDLE_MINUTES",
        "SIMLESS_GONE_MINUTES", "SIMLESS_UNUSED_DAYS",
    ]

    static func parse(_ event: SessionEvent) -> Self? {
        if event.hookEventName == "SessionStart" || event.hookEventName == "SubagentStart" { return .guidance }
        guard event.hookEventName == "PreToolUse", event.toolName == "Bash",
            let raw = event.toolInput?.command, raw.contains("simless") || raw.contains("xcodebuild")
        else { return nil }
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let foreground = event.toolInput?.background != true && command.utf8.count <= 4096
        if foreground, command.contains("xcodebuild"), let check = portableTest(command, cwd: event.cwd) {
            return .route(check)
        }
        guard command.contains("simless") else { return nil }
        if foreground,
            command.utf8.allSatisfy({ byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || " -_./:=,+@\t".utf8.contains(byte)
            })
        {
            // An agent's inline limits must not override the managed policy.
            var words = command.split(whereSeparator: \.isWhitespace)[...]
            while let first = words.first {
                let parts = first.split(separator: "=", omittingEmptySubsequences: false)
                guard parts.count == 2, limits.contains(String(parts[0])),
                    !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber)
                else { break }
                words = words.dropFirst()
            }
            if words.first == "simless", let verb = words.dropFirst().first {
                if words.contains("--help") || words.contains("-h") { return nil }
                guard commands.contains(String(verb)) else { return invokesSimless(command) ? .deny : nil }
                if verb == "down" && words.contains("--all") { return .deny }
                return .route(words.joined(separator: " "))
            }
        }
        return invokesSimless(command) ? .deny : nil
    }

    /// Translate only tests whose complete argument list Redline can represent.
    ///
    /// Leave device, OS, toolchain and build settings to the existing simulator policy.
    private static func portableTest(_ command: String, cwd: String?) -> String? {
        var input = command[...]
        var words = [String]()
        while let first = input.first {
            if first == " " || first == "\t" {
                input = input.dropFirst()
                continue
            }
            let quoted = first == "'" || first == "\""
            if quoted { input = input.dropFirst() }
            let value = input.prefix { quoted ? $0 != first : !$0.isWhitespace }
            guard !value.isEmpty,
                value.utf8.allSatisfy({ byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                        || " -_./:=".utf8.contains(byte)
                })
            else { return nil }
            input = input[value.endIndex...]
            if quoted {
                guard input.popFirst() == first, input.first?.isWhitespace != false else { return nil }
            }
            words.append(String(value))
        }
        var args = words[...]
        if args.first == "xcrun" || args.first == "/usr/bin/xcrun" { args = args.dropFirst() }
        guard let tool = args.popFirst(), tool == "xcodebuild" || tool == "/usr/bin/xcodebuild" else { return nil }
        var test = false
        var destination = false
        var project: String?
        var scheme: String?
        var selected = [String]()
        while let arg = args.popFirst() {
            switch arg {
            case "test" where !test:
                test = true
            case "-project", "-workspace":
                let suffix = arg == "-project" ? ".xcodeproj" : ".xcworkspace"
                guard project == nil, let path = args.popFirst(), !path.hasPrefix("-"), path.hasSuffix(suffix)
                else { return nil }
                project = path
            case "-scheme":
                guard scheme == nil, let name = args.popFirst(), !name.hasPrefix("-") else { return nil }
                scheme = name
            case "-destination":
                guard !destination, let value = args.popFirst(),
                    value == "platform=iOS Simulator" || value == "generic/platform=iOS Simulator"
                else { return nil }
                destination = true
            default:
                let flag = "-only-testing:"
                guard arg.hasPrefix(flag) else { return nil }
                let selector = arg.dropFirst(flag.count)
                let parts = selector.split(separator: "/", omittingEmptySubsequences: false)
                guard (1...3).contains(parts.count),
                    parts.allSatisfy({ part in
                        !part.isEmpty && part.first != "-" && part.first != "."
                            && part.allSatisfy { $0.isLetter || $0.isNumber || "_.-".contains($0) }
                    })
                else { return nil }
                selected.append(String(selector))
            }
        }
        guard test, let project, let scheme, !selected.isEmpty else { return nil }
        // A checkout can contain a Mac project alongside the configured iOS project.
        if !destination {
            guard let cwd, cwd.hasPrefix("/") else { return nil }
            let directory = URL(filePath: cwd, directoryHint: .isDirectory)
            guard let root = VerificationRequest.configRoot(directory) else { return nil }
            let config = root.appending(component: ".simless.json")
            guard (try? config.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let app = try? JSONDecoder().decode(
                    VerificationRequest.Configuration.self,
                    from: Data(contentsOf: config)
                ),
                app.scheme == scheme
            else { return nil }
            let base = URL(filePath: root.path, directoryHint: .isDirectory)
            let expected = URL(filePath: app.project, relativeTo: base).absoluteURL.standardizedFileURL
                .resolvingSymlinksInPath()
            let requested = URL(filePath: project, relativeTo: directory).absoluteURL.standardizedFileURL
                .resolvingSymlinksInPath()
            guard expected.path.hasPrefix(root.path + "/"), expected.path == requested.path,
                (try? requested.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return nil }
        }
        let check = ["test"] + selected + ["--project", project, "--scheme", scheme, "--prefer", "simulator"]
        return check.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
    }

    /// Look for a command head rather than matching examples, filenames or an already routed call.
    private static func invokesSimless(_ command: String, nested: Bool = false) -> Bool {
        var head = true
        var quote: Character?
        var escaped = false
        var comment = false
        var word = ""
        var simless = false
        var shell = false
        var script = false
        let prefixes = ["env", "command", "exec", "sudo", "nohup", "time", "if", "then", "else", "do", "!"]
        func finishWord() -> Bool {
            guard !word.isEmpty else { return false }
            defer { word = "" }
            if script {
                script = false
                return invokesSimless(word, nested: true)
            }
            if shell {
                if word.hasPrefix("-") {
                    script = !word.hasPrefix("--") && word.contains("c")
                    shell = !script
                } else {
                    shell = false
                }
                return false
            }
            if simless {
                if word == "-v" || word == "--verbose" { return false }
                simless = false
                return commands.contains(word) || word == "clean" || word == "calibrate"
            }
            guard head else { return false }
            let name = (word as NSString).lastPathComponent
            if prefixes.contains(name) || word.contains("=") || word.hasPrefix("-") { return false }
            head = false
            simless = name == "simless"
            shell = !nested && ["sh", "bash", "zsh"].contains(name)
            script = !nested && name == "eval"
            return false
        }
        for character in command {
            if comment && character != "\n" { continue }
            comment = false
            if escaped {
                if character != "\n" { word.append(character) }
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if let current = quote {
                if character == current { quote = nil } else { word.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "#" && word.isEmpty {
                comment = true
            } else if ";&|()\u{60}{}\n".contains(character) {
                if finishWord() { return true }
                head = true
                simless = false
                shell = false
                script = false
            } else if character.isWhitespace || "<>".contains(character) {
                if finishWord() { return true }
            } else {
                word.append(character)
            }
        }
        return finishWord()
    }
}

extension RunStore {
    /// Return nil to use the other hooks.
    ///
    /// A denied call has no corresponding PostToolUse event.
    func verificationReply(
        _ event: SessionEvent,
        agent: Agent,
        link: UUID,
        input: Data,
        settings: URL? = nil
    ) throws -> Data? {
        guard let action = VerificationHook.parse(event) else { return nil }
        guard let connection = try activeSessions().links[agent.rawValue], connection.id == link,
            connection.installed(agent, in: settings ?? connection.settingsFile(for: agent))
        else { return Data() }
        if action == .deny {
            return try Self.stopOriginal(
                "Run a foreground check separately with redline verify simless or redline verify test Target/Suite. "
                    + "Keep shared cleanup and calibration outside agent checks."
            )
        }
        var reviewOnly = false
        if agent == .codex, case .route = action {
            struct Target: Decodable {
                let reviewOnly: Bool?
                let toolTargetIsRemote: Bool?
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let target = try? decoder.decode(Target.self, from: input), target.toolTargetIsRemote != true else {
                return try Self.stopOriginal(
                    "Redline cannot route this target. Run redline verify test Target/Suite or "
                        + "redline verify simless on the connected Mac."
                )
            }
            reviewOnly = target.reviewOnly == true
        }
        // Codex can review a rewrite without executing it or sending a PostToolUse event.
        if !reviewOnly { try receive(event, agent: agent, connection: link) }
        let log = try activeSessions()
        guard log.links[agent.rawValue]?.id == link,
            let session = log.sessions.first(where: {
                $0.link == link && $0.key == event.sessionID && $0.agent == agent.rawValue
                    && !$0.ended && !$0.interrupted
            })
        else {
            if action == .guidance { return Data() }
            return try Self.stopOriginal("Reconnect Redline and start a new chat before running a check.")
        }
        if case .route(let command) = action {
            guard let call = event.toolUseID, !call.isEmpty, call.utf8.count <= 256,
                reviewOnly || session.pending.contains(call)
            else {
                return try Self.stopOriginal("Redline cannot verify this check request.")
            }
            let executable = connection.executable.replacing("'", with: "'\\''")
            return try SessionEvent.reply("'\(executable)' verify \(command)", input: input, agent: agent)
        }
        let context = ["hookEventName": event.hookEventName, "additionalContext": VerificationHook.instructions]
        return try JSONSerialization.data(withJSONObject: ["hookSpecificOutput": context])
    }
}
#endif
