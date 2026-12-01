#if os(macOS)
import Darwin
import Foundation
import Synchronization

/// The menu bar app's own updates: it looks for a newer release when it starts and once a day, and
/// when a build sends a newer kit than this hub's, and then runs `redline update` in the background.
///
/// The update runs the installer, which stops this app and opens the new one. So it runs as the
/// installed `redline` command, whose path the installer's stop doesn't match, in a session of its
/// own, which launchd doesn't end with the app's process group, and not as this app's child: the
/// installer finds the app to stop with `pgrep` and `pkill`, which skip their own ancestors.
final class AutoUpdate: Sendable {
    private let paths: HubPaths
    private let log: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "Redline.update", qos: .utility)
    private let state = Mutex(State())
    private let timer: any DispatchSourceTimer

    private struct State {
        var checkedAt: Date?
    }

    /// How often the app looks for a release.
    static let interval: TimeInterval = 24 * 60 * 60
    /// The soonest a newer kit makes the app look again after a look.
    static let shortestInterval: TimeInterval = 60 * 60
    /// How long after the start the first look waits, so the hub is up first.
    static let firstLookDelay: TimeInterval = 30

    /// The installed `redline` command, which the update runs.
    static var command: URL { AgentSettings.homeDirectory().appending(path: ".local/bin/redline") }

    init(paths: HubPaths, log: @escaping @Sendable (String) -> Void) {
        self.paths = paths
        self.log = log
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    /// Looks soon after the start, then every hour whether a day has passed since the last look.
    ///
    /// Hourly, by the clock: a timer of a whole day stops counting while the Mac sleeps.
    func start() {
        timer.schedule(deadline: .now() + Self.firstLookDelay, repeating: Self.shortestInterval, leeway: .seconds(60))
        timer.setEventHandler { [weak self] in self?.look(after: AutoUpdate.interval) }
        timer.resume()
    }

    /// A build sent `kitVersion`, newer than this hub's: look for a release now, unless the app
    /// looked within the last hour.
    func kitIsNewer(_ kitVersion: String) {
        queue.async { [weak self] in
            guard let self else { return }
            log("A build has kit \(kitVersion), newer than this Redline (\(Update.version))")
            look(after: Self.shortestInterval)
        }
    }

    /// Looks for a release when the last look was at least `interval` ago, and starts the update
    /// when the release is newer.
    ///
    /// An update that fails leaves this app running, and the next look that is due tries again. An
    /// update still running when one is due is safe: `redline update` runs one at a time.
    private func look(after interval: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(queue))
        let isDue = state.withLock { state in
            guard Date.now.timeIntervalSince(state.checkedAt ?? .distantPast) >= interval else {
                return false
            }
            state.checkedAt = .now
            return true
        }
        guard isDue, let tag = Update.latestReleaseTag(), let latest = Update.version(inTag: tag),
            Update.isNewer(latest, than: Update.version)
        else { return }
        startUpdate(to: latest)
    }

    private func startUpdate(to latest: String) {
        let command = Self.command
        guard FileManager.default.isExecutableFile(atPath: command.path) else {
            log("Redline \(latest) is out, but \(command.path) isn't there to install it. Run the installer again.")
            return
        }
        let output = paths.hub.appending(path: "update.log")
        log("Redline \(latest) is out; updating in the background (output: \(output.path))")
        do {
            try Self.spawnDetached(command, ["update"], output: output)
        } catch {
            log("Couldn't start redline update: \(error.localizedDescription)")
        }
    }

    /// Starts `executable` in a session of its own, with no input and its output appended to
    /// `output`, and doesn't wait for it.
    ///
    /// A shell in the new session starts it in the background and exits at once, so it isn't this
    /// process's descendant: launchd becomes its parent.
    static func spawnDetached(_ executable: URL, _ arguments: [String], output: URL) throws {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, output.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        // The command and its arguments go to the shell as $0 and $@, so none is parsed as code.
        let shell = "/bin/sh"
        let argv = ([shell, "-c", #""$0" "$@" &"#, executable.path] + arguments).map { strdup($0) } + [nil]
        defer {
            for argument in argv { free(argument) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, shell, &actions, &attributes, argv, environ)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        // The shell exits as soon as it has started the command; collected, it leaves no zombie.
        var shellStatus: Int32 = 0
        waitpid(pid, &shellStatus, 0)
    }
}
#endif
