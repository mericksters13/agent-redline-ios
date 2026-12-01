#if os(macOS)
import AppKit
import Foundation
import Synchronization

/// The `claude` command, which starts a new chat by itself and moves it into the desktop app with
/// `--desktop --resume`.
///
/// It has its own sign-in, separate from the desktop app's.
enum ClaudeCLI {
    /// The first version with `--desktop`.
    static let desktopVersion = [2, 1, 285]
    /// The last check, which `checkReadiness()` reuses for a minute.
    private static let lastCheck = Mutex<ReadinessCheck?>(nil)

    private struct ReadinessCheck {
        var readiness: Readiness
        var checkedAt: Date
    }

    /// Where the claude command stands for starting new chats and reopening closed ones.
    enum Readiness: Equatable, Sendable {
        case ready
        /// Found, but `claude --version` failed or didn't finish in time.
        case doesNotRun
        /// Not found, too old for the Claude app, which is installed, or not signed in.
        case needs(Need)
    }

    /// Signed in with `claude auth login`, and, with the desktop app installed, new enough to open
    /// a chat in it.
    ///
    /// Checked at most every minute.
    static func isReady() -> Bool {
        checkReadiness() == .ready
    }

    /// Checks the claude command that delivery uses, for delivery and the menu bar panel alike.
    ///
    /// The command is looked for every time, which only reads the disk. A check of running it is
    /// reused for a minute, except one that failed when `recheckingFailure` is true: the panel asks
    /// for that, so a fix shows as soon as the user makes it.
    static func checkReadiness(recheckingFailure: Bool = false) -> Readiness {
        guard let claude = AgentCommand.locate(.claude) else { return .needs(.install) }
        if let check = lastCheck.withLock({ $0 }), Date.now.timeIntervalSince(check.checkedAt) < 60,
            check.readiness == .ready || !recheckingFailure
        {
            return check.readiness
        }
        let readiness = checkReadiness(of: claude, isClaudeAppInstalled: AgentCommand.isClaudeAppInstalled())
        lastCheck.withLock { $0 = ReadinessCheck(readiness: readiness, checkedAt: .now) }
        return readiness
    }

    /// Checks the command at `claude` with `claude --version` and `claude auth status`, neither of
    /// which reaches a chat.
    ///
    /// Parks the caller's thread while the command runs, for at most 10 seconds each time.
    static func checkReadiness(of claude: URL, isClaudeAppInstalled: Bool) -> Readiness {
        guard let output = CommandOutput.run(claude, ["--version"]) else { return .doesNotRun }
        let missing = needs(
            isInstalled: true,
            version: version(in: output) ?? [],
            isSignedIn: CommandOutput.run(claude, ["auth", "status"]) != nil,
            isClaudeAppInstalled: isClaudeAppInstalled
        )
        return missing.first.map { .needs($0) } ?? .ready
    }

    /// What the claude command still needs before it can start new chats.
    enum Need: Equatable, Sendable {
        case install, update, signIn
    }

    /// What the claude command still needs, in the order to do it; empty when it is ready.
    static func needs(isInstalled: Bool, version: [Int], isSignedIn: Bool, isClaudeAppInstalled: Bool) -> [Need] {
        guard isInstalled else { return [.install] }
        var needs: [Need] = []
        if isClaudeAppInstalled, version.lexicographicallyPrecedes(desktopVersion) { needs.append(.update) }
        if !isSignedIn { needs.append(.signIn) }
        return needs
    }

    /// For setup: the claude command installed, new enough for the desktop app, and signed in.
    ///
    /// When `isAsking`, runs `claude update` in this terminal as needed. It never asks for
    /// `claude auth login`: open chats take reports without it, and delivery asks for it when a
    /// report needs a new or closed chat. Prints what is still missing, and never stops setup.
    /// False when something is still missing.
    static func prepare(isAsking: Bool) -> Bool {
        let claude = AgentCommand.locate(.claude)
        let isClaudeAppInstalled = AgentCommand.isClaudeAppInstalled()
        func missing() -> [Need] {
            guard let claude else {
                return needs(
                    isInstalled: false,
                    version: [],
                    isSignedIn: false,
                    isClaudeAppInstalled: isClaudeAppInstalled
                )
            }
            return needs(
                isInstalled: true,
                version: CommandOutput.run(claude, ["--version"]).flatMap { version(in: $0) } ?? [],
                isSignedIn: CommandOutput.run(claude, ["auth", "status"]) != nil,
                isClaudeAppInstalled: isClaudeAppInstalled
            )
        }
        var left = missing()
        if isAsking, let claude, left.contains(.update) {
            print(
                "Updating the claude command: opening new chats in the Claude app needs \(desktopVersionText) or later."
            )
            _ = runInteractively(claude, ["update"])
            left = missing()
        }
        for need in left {
            print(
                need == .signIn
                    ? "Claude Code: the claude command isn't signed in. Open chats take reports without it. When a report needs a new or closed chat, Redline asks you to run claude auth login."
                    : instruction(for: need)
            )
        }
        lastCheck.withLock { $0 = nil }
        return left.isEmpty
    }

    /// What the user runs for a need, with why.
    static func instruction(for need: Need) -> String {
        switch need {
        case .install:
            """
            Claude Code: the claude command isn't installed. It starts new Claude Code chats for reports. Install it, then run the Redline installer again, which also adds Redline's MCP server to Claude Code:
              \(command(for: .install))
            """
        case .update:
            """
            Claude Code: the claude command is too old to open new chats in the Claude app (\(desktopVersionText) or later). Update it:
              \(command(for: .update))
            """
        case .signIn:
            """
            Claude Code: the claude command isn't signed in. It starts new Claude Code chats for reports, and keeps its own sign-in, separate from the Claude app's. Sign it in:
              \(command(for: .signIn))
            """
        }
    }

    /// What the user runs in Terminal for a need, which setup prints and the panel shows.
    static func command(for need: Need) -> String {
        switch need {
        case .install: "curl -fsSL https://claude.ai/install.sh | bash"
        case .update: "claude update"
        case .signIn: "claude auth login"
        }
    }

    /// The script Terminal runs when the panel's button fixes `need`: the claude command at
    /// `claude`, with `configFolder` as `CLAUDE_CONFIG_DIR` when the hub has one and none when it
    /// doesn't, so it signs in or updates the command delivery checks.
    ///
    /// Nil for a need without a button: installing runs a download, which the user does themselves.
    static func terminalScript(for need: Need, claude: URL, configFolder: String?) -> String? {
        let arguments: String
        switch need {
        case .signIn: arguments = "auth login"
        case .update: arguments = "update"
        case .install: return nil
        }
        func quoted(_ text: String) -> String { "'" + text.replacing("'", with: #"'\''"#) + "'" }
        var lines = ["#!/bin/zsh", "# Opened by Redline's menu bar panel."]
        // Without one in the hub, a value the terminal's startup files export is cleared, so the
        // command signs in the same settings folder that delivery checks.
        lines.append(configFolder.map { "export CLAUDE_CONFIG_DIR=\(quoted($0))" } ?? "unset CLAUDE_CONFIG_DIR")
        lines += [
            "\(quoted(claude.path)) \(arguments)",
            #"echo "\nWhen this is done, close this window and open Redline's menu again.""#,
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// Opens Terminal running the claude command's own fix for `need`, such as its sign-in.
    ///
    /// The user finishes a sign-in in the browser. Redline never sees it.
    ///
    /// False when there is no claude command or no script for `need`, or Terminal couldn't open.
    @MainActor
    static func openInTerminal(_ need: Need) -> Bool {
        guard let claude = AgentCommand.locate(.claude),
            let script = terminalScript(
                for: need,
                claude: claude,
                configFolder: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            )
        else { return false }
        // A .command file opens in Terminal, or the terminal the user chose for such files, with no
        // permission to control another app.
        let file = FileManager.default.temporaryDirectory.appending(path: "redline-claude-\(need).command")
        do {
            try Data(script.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            return false
        }
        // The next check runs the command again rather than reuse the failed one.
        lastCheck.withLock { $0 = nil }
        return NSWorkspace.shared.open(file)
    }

    /// `desktopVersion` as text, such as "2.1.285".
    private static var desktopVersionText: String {
        desktopVersion.map(String.init).joined(separator: ".")
    }

    /// Runs the command in this terminal, so the user can answer it.
    ///
    /// True when it succeeds.
    private static func runInteractively(_ executable: URL, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            printError("Couldn't run \(executable.path): \(error.localizedDescription)")
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// "2.1.289 (Claude Code)" as [2, 1, 289].
    static func version(in text: String) -> [Int]? {
        let numbers = text.split(separator: " ").first?.split(separator: ".").compactMap { Int($0) } ?? []
        return numbers.count == 3 ? numbers : nil
    }

}
#endif
