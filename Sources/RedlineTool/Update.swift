#if os(macOS)
import Darwin
import Foundation
import Synchronization

/// Updates Redline on this Mac to the latest release, the same way the installer does.
///
/// `redline update` runs it in the foreground; the menu bar app runs `redline update` in the
/// background (see `AutoUpdate`).
enum Update {
    /// This build's version, which the MCP server reports and `redline update` compares with the
    /// latest release.
    ///
    /// The same as `HubLink.kitVersion`, `version` in scripts/build-hub-app.sh and package.json.
    static let version = "0.1.10"

    /// The repository whose releases are installed.
    static let repository = "mericksters13/agent-redline-ios"

    /// True when version `a` is newer than version `b`, comparing up to three numbers.
    ///
    /// A part that isn't a number counts as 0, as in the installer's `older_than`.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            let numbers = version.split(separator: ".", omittingEmptySubsequences: false).prefix(3).map { Int($0) ?? 0 }
            return numbers + Array(repeating: 0, count: 3 - numbers.count)
        }
        return parts(b).lexicographicallyPrecedes(parts(a))
    }

    /// The version in a release tag, such as "0.1.10" for "0.1.10" or "v0.1.10".
    ///
    /// Nil for a tag that isn't a version: the release is then not installed.
    static func version(inTag tag: String) -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count),
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        return version
    }

    /// The latest release's tag, as GitHub's API gives it, from the JSON of
    /// `/repos/{repository}/releases/latest`.
    static func latestTag(inReleaseJSON data: Data) -> String? {
        struct Release: Decodable {
            var tag: String

            private enum CodingKeys: String, CodingKey {
                case tag = "tag_name"
            }
        }
        return try? JSONDecoder().decode(Release.self, from: data).tag
    }

    /// The latest release's tag, such as "0.1.10", or nil when GitHub can't be reached.
    ///
    /// Parks the calling thread for at most 20 seconds.
    static func latestReleaseTag() -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest"),
            let data = download(url)
        else { return nil }
        return latestTag(inReleaseJSON: data)
    }

    /// The contents at `url`, or nil when the download failed.
    ///
    /// Parks the calling thread for at most 20 seconds.
    private static func download(_ url: URL) -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Redline/\(version)", forHTTPHeaderField: "User-Agent")
        let result = Mutex<Data?>(nil)
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            if let data, (response as? HTTPURLResponse)?.statusCode == 200 { result.withLock { $0 = data } }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 25) == .timedOut { task.cancel() }
        return result.withLock { $0 }
    }

    /// `redline update`: installs the latest release when it is newer than this build.
    ///
    /// Runs that release's installer with `--no-input`, so it asks nothing and changes no setting
    /// that isn't Redline's. Prints what it does; returns the exit status.
    ///
    /// One update runs at a time: a second waits for nothing and says one is running.
    static func run(paths: HubPaths) -> Int32 {
        // In this user's temporary folder, not Redline's, which an earlier version's may still have
        // to move to.
        let lock = open(
            FileManager.default.temporaryDirectory.appending(path: "redline-update.lock").path,
            O_RDWR | O_CREAT | O_CLOEXEC,
            0o644
        )
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            print(
                "Another Redline update is running. One the menu bar app started writes to \(paths.hub.appending(path: "update.log").path)."
            )
            return 1
        }
        // Held until the process exits, which lets go of the lock.
        print("\(Date.now.formatted(.iso8601)) Redline \(version) is installed. Looking for a newer release.")
        guard let tag = latestReleaseTag() else {
            print(
                "Couldn't read the latest release from GitHub. Check your internet connection, then run redline update again."
            )
            return 1
        }
        guard let latest = version(inTag: tag) else {
            print("The latest release, \(tag), has no version number, so it wasn't installed.")
            return 1
        }
        // An install that replaced this command but not the app leaves the app older: the update
        // goes on until both are the release's.
        let app = installedAppVersion()
        let installed = olderVersion(version, app)
        guard isNewer(latest, than: installed) else {
            print("Redline \(version) is up to date. The latest release is \(latest).")
            return 0
        }
        if installed != version { print("The menu bar app is still Redline \(installed).") }
        print("Installing Redline \(latest).")
        guard let url = URL(string: "https://raw.githubusercontent.com/\(repository)/\(tag)/install.sh"),
            let script = download(url)
        else {
            print(
                "Couldn't download the installer of Redline \(latest). Check your internet connection, then run redline update again."
            )
            return 1
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "redline-update-\(getpid())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "install.sh")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try script.write(to: file)
        } catch {
            print("Couldn't save the installer to \(folder.path): \(error.localizedDescription)")
            return 1
        }
        // The installer stops the app, and gives up when the app is still handing a report over
        // after 15 seconds: so the update waits for that first.
        let hub = HubProcess.running(paths)
        if let hub { waitForHandoffs(by: hub, paths: paths) }
        // The installer outside a checkout downloads the source at REDLINE_REF: the release's tag.
        let installer = Process()
        installer.executableURL = URL(filePath: "/bin/bash")
        installer.arguments = [file.path, "--no-input"]
        var environment = ProcessInfo.processInfo.environment
        environment["REDLINE_REF"] = tag
        environment["REDLINE_REPO"] = nil
        installer.environment = environment
        installer.standardInput = FileHandle.nullDevice
        // What this process printed comes before the installer's own output, in a log file too.
        fflush(stdout)
        do {
            try installer.run()
        } catch {
            print("Couldn't run the installer: \(error.localizedDescription)")
            return 1
        }
        installer.waitUntilExit()
        if installer.terminationStatus != 0, let hub { reopenIfStopped(hub, paths: paths) }
        return installer.terminationStatus
    }

    /// The menu bar app's version, when it's installed and says one.
    static func installedAppVersion() -> String? {
        HubProcess.installedApp().flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
    }

    /// The older of this command's version and the app's, or the command's without an app.
    static func olderVersion(_ command: String, _ app: String?) -> String {
        guard let app, isNewer(command, than: app) else { return command }
        return app
    }

    /// The longest the update waits for the app to finish handing reports over.
    static let longestHandoffWait: TimeInterval = 10 * 60

    /// Waits, at most `longestHandoffWait`, while the hub `pid` hands a report over to its chat.
    private static func waitForHandoffs(by pid: Int32, paths: HubPaths) {
        let end = Date.now.addingTimeInterval(longestHandoffWait)
        var isWaiting = false
        while Inbox.reportsHandedOver(by: pid, paths: paths) > 0, Date.now < end {
            if !isWaiting {
                print("Redline is handing a report over to its chat. Waiting for that before updating.")
                fflush(stdout)
                isWaiting = true
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// After a failed install: opens the app again when the installer stopped it, and when the
    /// installer told it to stop but gave up while it handed a report over, once it has quit.
    ///
    /// Nothing else opens it again: the app isn't kept alive by launchd.
    private static func reopenIfStopped(_ pid: Int32, paths: HubPaths) {
        let end = Date.now.addingTimeInterval(longestHandoffWait)
        while HubProcess.running(paths) == pid, Inbox.reportsHandedOver(by: pid, paths: paths) > 0, Date.now < end {
            Thread.sleep(forTimeInterval: 2)
        }
        // A handoff can end just before the app quits.
        for _ in 0..<10 where HubProcess.running(paths) == pid { Thread.sleep(forTimeInterval: 1) }
        guard HubProcess.running(paths) == nil else { return }
        print("The update failed after it stopped Redline. Opening Redline again.")
        HubProcess.startIfNeeded(paths)
    }
}
#endif
