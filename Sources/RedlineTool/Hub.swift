#if os(macOS)
import AppKit
import Darwin
import Network
import SwiftUI
import Synchronization
import SystemConfiguration

/// Takes reports off paired phones and simulators and files them in the inbox.
///
/// An app on a phone offers its reports over the local network or over Tailscale;
/// simulator apps' folders are on the Mac, so the hub sees their reports as they're saved.
///
/// Thread safety: everything that changes while the hub runs is in `state`, a `Mutex`, apart from
/// `chatsWatchers`, which has its own. `simulators`, `builds`, `listener`, `handoff`, `discovery` and
/// `pidLock` are written once in `start()`, before any source, queue or listener that reads them
/// starts, and only read afterwards; `start()` and `stop()` run under `lifecycle`, so a stop
/// waits for a start under way, and `stop()` runs once and leaves `hub.pid` alone unless
/// `start()` took the lock.
/// `whenListenerFails` and `whenKitIsNewer` are set before `start()` and only read afterwards.
/// `logDescriptor` is used only on `writer`.
///
/// HubListener, SimulatorWatcher and Handoff hold the process hub unowned.
/// PhoneLink uses a weak reference because phone work can outlive the hub.
final class Hub: @unchecked Sendable {
    let paths: HubPaths
    let devicectl: Devicectl
    /// Apps given on the command line, watched whether or not a chat is open for them.
    private let fixedApps: [String]
    private let startedAt = Date.now
    private let state: Mutex<State>
    /// Watchers of the chat record folders; nil once the hub has stopped.
    ///
    /// The sessions folder's watcher can be added after `start()`, once Claude Code makes it.
    private let chatsWatchers = Mutex<[DispatchSourceFileSystemObject]?>([])
    /// Claude Code's open chats.
    ///
    /// It runs no hooks, so its chats are found from its own files.
    private let claudeChats: @Sendable () -> [ClaudeSessions.Session]
    private var simulators: SimulatorWatcher?
    private var builds: PhoneBuildWatcher?
    private var listener: HubListener?
    private var doctor: DoctorConnection?
    private var handoff: Handoff?
    private var runMonitor: RunMonitor?
    private var discovery: DispatchSourceTimer?
    /// The descriptor that holds the lock on `hub.pid` while the hub runs.
    private var pidLock: Int32 = -1
    /// hub.log, open for appending; only touched on `writer`.
    private var logDescriptor: Int32 = -1
    private let queue = DispatchQueue(label: "Redline.hub", qos: .utility)
    /// Writes the hub's files, in order, outside the lock: state.json, tokens.json, status.json
    /// and the log.
    private let writer = DispatchQueue(label: "Redline.hub.writer", qos: .utility)
    /// Answers phones' questions about chats: project scans, the Codex database and git, which can
    /// take seconds.
    ///
    /// Its own queue, so an upload never waits behind one.
    private let directory = DispatchQueue(label: "Redline.hub.directory", qos: .userInitiated)
    /// Takes offers and files uploads for connections, which write up to `largestReport` bytes.
    private let inbox = DispatchQueue(label: "Redline.hub.inbox", qos: .userInitiated)
    /// Opens apps on phones for Tailscale checks, which waits on devicectl for seconds.
    private let checks = DispatchQueue(label: "Redline.hub.checks", qos: .userInitiated)
    private let network = NWPathMonitor()
    /// Held while the hub starts and while it stops.
    ///
    /// A stop asked for while the hub starts, such as by the menu bar app taking over as soon as
    /// the status is written, waits until everything it has to stop exists. A recursive lock
    /// rather than a `Mutex`: a listener that fails at once stops the hub from inside `start()`,
    /// on the same thread.
    private let lifecycle = NSRecursiveLock()
    /// True once `stop()` has run; only touched under `lifecycle`.
    private var isStopped = false

    private struct State {
        var currentApps: [String] = []
        var firstReport: FirstReportCheck?
        var reportConnection = FirstReportCheck.Connection.connecting
        var sources: [String: SourceState] = [:]
        var tokens: [String: String] = [:]
        var links: [String: PhoneLink] = [:]
        var phoneStates: [String: HubStatus.Phone] = [:]
        var hosts: [String] = []
        /// The Mac's Tailscale address, while Tailscale is connected.
        var remoteHost: String?
        /// The latest Tailscale check of each paired phone, by UDID.
        ///
        /// Memory only.
        var tailscaleChecks: [String: TailscaleCheck] = [:]
        /// Files with a write already queued on `writer`, which takes the newest state when it runs.
        var queuedWrites: Set<SavedFile> = []
        /// Reports being moved into the inbox, by source key and report ID, so a second copy of one
        /// that arrives at the same time isn't filed too.
        var filing: Set<String> = []
        /// Set once `stop()` has drained the inbox: no report is filed after the last writes.
        var isStopping = false
        /// How many times each app was built for iPhones, so only the looks after its last build
        /// run; nil's for builds that can't be told apart.
        var builds: [String?: Int] = [:]
    }

    private enum SavedFile: CustomStringConvertible {
        case state, tokens, status

        var description: String {
            switch self {
            case .state: "state.json"
            case .tokens: "tokens.json"
            case .status: "status.json"
            }
        }
    }

    /// How often the hub looks for newly paired phones and the apps newly installed on them.
    ///
    /// Changes to the Mac's network, apps installed on a simulator, and apps Xcode builds for
    /// iPhones are noticed as they happen; for those this is only a backstop.
    static let discoveryInterval: TimeInterval = 1800
    /// How long after Xcode builds a watched app for iPhones the hub looks for it on the paired
    /// phones: Xcode installs it after the build, which takes seconds to a minute or two.
    static let looksAfterBuild: [TimeInterval] = [20, 90]
    /// hub.log is moved to hub.log.1 once it grows past this.
    static let largestLog = 5_000_000

    /// The apps the hub takes reports from: those of the open chats and of chats before them, and
    /// any given on the command line.
    var apps: [String] { state.withLock { $0.currentApps } }

    init(
        paths: HubPaths,
        devicectl: Devicectl,
        apps: [String],
        claudeChats: @escaping @Sendable () -> [ClaudeSessions.Session] = ClaudeSessions.openSessions
    ) {
        self.paths = paths
        self.devicectl = devicectl
        fixedApps = apps
        self.claudeChats = claudeChats
        state = Mutex(State())
        let sources = StoredFile.load([String: SourceState].self, from: paths.state, decoder: HubPaths.decoder) {
            log($0)
        }
        let tokens = StoredFile.load([String: String].self, from: paths.tokens, decoder: HubPaths.decoder) { log($0) }
        state.withLock { state in
            state.sources = sources ?? [:]
            state.tokens = tokens ?? [:]
        }
    }

    // MARK: - Lifecycle

    /// Raises the limit on open files from the 256 an app opened from the Finder gets, as far as the
    /// system allows.
    ///
    /// The simulator watcher keeps one folder open for each simulator, and a Mac that has had Xcode
    /// for years can have hundreds of them.
    private static func allowMoreOpenFiles() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        // macOS turns down a soft limit above OPEN_MAX, whatever the hard limit says.
        let wanted = min(limit.rlim_max, rlim_t(OPEN_MAX))
        guard limit.rlim_cur < wanted else { return }
        limit.rlim_cur = wanted
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    /// Starts taking reports.
    ///
    /// False when another hub holds the lock on `hub.pid`, or it can't be taken; then nothing
    /// starts.
    @discardableResult
    func start() -> Bool {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        try? FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        guard let pidLock = HubProcess.lock(paths) else {
            log(
                HubProcess.running(paths).map { "Another hub is running (pid \($0)); this one doesn't start" }
                    ?? "Couldn't open \(paths.pid.path); the hub doesn't start"
            )
            return false
        }
        self.pidLock = pidLock
        Self.allowMoreOpenFiles()
        // Everything a source or queue reads is in place before any of them starts.
        handoff = Handoff(hub: self)
        simulators = SimulatorWatcher(hub: self)
        builds = PhoneBuildWatcher(hub: self)
        listener = HubListener(hub: self)
        let hosts = Self.addresses()
        let remoteHost = Self.tailscaleAddress()
        state.withLock { state in
            state.hosts = hosts
            state.remoteHost = remoteHost
        }

        updateApps(isStarting: true)
        // Before anything else, so the menu bar app taking over from this hub finds the apps it was
        // given on the command line.
        writeStatus()
        log(apps.isEmpty ? "Hub started; no chats open yet" : "Hub started for \(apps.joined(separator: ", "))")
        watchChats()
        ChatDirectory.warm(paths: paths)
        handoff?.handOverRecent()
        simulators?.rescan()
        builds?.start()
        listener?.start()
        // A listener that failed at once has stopped the hub, and `whenListenerFails` says so.
        guard !isStopped else { return true }
        doctor = DoctorConnection.start(paths: paths) { [weak self] request in
            self?.doctorReply(request) ?? DoctorConnection.Reply(id: request.id, pid: 0, isMacApp: false, checks: [])
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.discoveryInterval, leeway: .seconds(60))
        timer.setEventHandler { [weak self] in self?.discover(includingNewApps: true) }
        timer.resume()
        discovery = timer
        runMonitor = RunMonitor(paths)
        // A new Wi-Fi network or address, or Tailscale connecting, means apps need the new address.
        network.pathUpdateHandler = { [weak self] _ in
            guard let self else { return }
            let now = (hosts: Self.addresses(), remoteHost: Self.tailscaleAddress())
            let known = state.withLock { (hosts: $0.hosts, remoteHost: $0.remoteHost) }
            guard now != known else { return }
            discover(includingNewApps: false)
        }
        network.start(queue: queue)
        return true
    }

    /// Stops taking reports, lets the reports being handed over reach their chats and queued
    /// writes land, then releases `hub.pid`.
    ///
    /// A hub that starts next, such as the menu bar app taking over, hands over again only what
    /// this one gave back, so no report starts two chats. Called again, it waits for the first call
    /// to finish. A hub that never took the lock on `hub.pid`, because another hub runs, leaves
    /// that hub's file alone. Parks the calling thread while hand-overs finish, which can take
    /// minutes: called from a signal's queue, the panel's Quit off the main thread, or as the
    /// process ends.
    func stop() {
        lifecycle.withLock {
            guard !isStopped else { return }
            isStopped = true
            discovery?.cancel()
            runMonitor?.stop()
            chatsWatchers.withLock { watchers in
                for watcher in watchers ?? [] { watcher.cancel() }
                watchers = nil
            }
            network.cancel()
            doctor?.stop()
            listener?.stop()
            // Before the simulator watcher: stopping it waits for a rescan under way, and hand-overs
            // queued meanwhile, or reports that rescan finds, must not start new chats.
            handoff?.finish()
            simulators?.stop()
            builds?.stop()
            // A connection the listener took can still be filing a report: it finishes, with its
            // delivered ID queued to write, and later uploads are turned down.
            inbox.sync { state.withLock { $0.isStopping = true } }
            let heldLock = pidLock >= 0
            if heldLock { log("Hub stopped") }
            // Queued writes land before the process exits.
            flushWrites()
            guard heldLock else { return }
            // The file goes first, then the lock, so no other hub ever reads this pid as running.
            try? FileManager.default.removeItem(at: paths.pid)
            close(pidLock)
            pidLock = -1
        }
    }

    /// Set before `start()` by the menu bar app, which shows why the listener failed and then exits.
    var whenListenerFails: (@Sendable (String) -> Void)?

    /// Set before `start()` by the menu bar app, which updates itself when a build sends a newer kit
    /// version than this hub's.
    var whenKitIsNewer: (@Sendable (String) -> Void)?

    /// The hub can't take reports without its listener: it stops, so the next chat starts a new
    /// one, and exits, or first tells `whenListenerFails`.
    func listenerFailed(_ reason: String) {
        log(reason)
        stop()
        guard let whenListenerFails else { exit(1) }
        whenListenerFails(reason)
    }

    /// Waits until every file write queued so far has landed.
    func flushWrites() {
        writer.sync {}
    }

    // MARK: - Discovery

    /// Fresh installations postpone phone discovery until the user enables it.
    var localOnly: Bool {
        FileManager.default.fileExists(atPath: paths.root.appending(component: "local-only").path)
    }

    func enablePhoneReports() throws {
        try lifecycle.withLock {
            guard !isStopped, localOnly else { return }
            try FileManager.default.removeItem(at: paths.root.appending(component: "local-only"))
            listener?.watchForWakingPhones()
        }
    }

    func refreshReportDevices() {
        queue.async { [weak self] in self?.discover(includingNewApps: true) }
    }

    func setFirstReport(_ check: FirstReportCheck?) {
        state.withLock {
            $0.firstReport = check
            $0.reportConnection = .connecting
        }
        refreshReportDevices()
    }

    func installed(_ address: HubMessage.Address, for bundle: String) {
        state.withLock {
            guard let check = $0.firstReport, check.matches(device: address.device, bundle: bundle),
                address.firstReportChatID == check.chat.id
            else { return }
            if $0.reportConnection == .connecting { $0.reportConnection = .addressWritten }
        }
    }

    func reportConnection(_ check: FirstReportCheck) -> FirstReportCheck.Connection {
        state.withLock { $0.firstReport == check ? $0.reportConnection : .connecting }
    }

    func firstReportChat(device: String, bundleID: String) -> String? {
        state.withLock { state in
            guard let target = state.firstReport, target.matches(device: device, bundle: bundleID) else { return nil }
            return target.chat.id
        }
    }

    private func discover(includingNewApps: Bool) {
        let hosts = Self.addresses()
        let remoteHost = Self.tailscaleAddress()
        state.withLock { state in
            state.hosts = hosts
            state.remoteHost = remoteHost
        }
        if includingNewApps { simulators?.rescan() }
        if localOnly {
            writeStatus()
            return
        }
        // Phones already known still get the new address when the paired list can't be read.
        let links: [PhoneLink]
        do {
            let paired = try devicectl.pairedPhones()
            forgetPhones(except: Set(paired.map(\.udid)))
            links = paired.map { link(for: $0) }
        } catch {
            log("Couldn't list paired phones: \(error.localizedDescription)")
            links = state.withLock { Array($0.links.values) }
        }
        for link in links {
            // Off every network, phones keep the address they have, which works again once the Mac
            // is back on theirs. A Mac with only its Tailscale address still gives that.
            if hosts.isEmpty && remoteHost == nil {
                link.macDidGoOffline()
            } else {
                link.update(
                    hosts: hosts,
                    remoteHost: remoteHost,
                    port: HubListener.port,
                    includingNewApps: includingNewApps
                )
            }
        }
        writeStatus()
    }

    /// A chat opening or closing changes the apps to take reports from: the hub's own chat
    /// records, and the session files of Claude Code's chats.
    private func watchChats() {
        let folder = Chats.folder(paths)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for folder in [folder.path] + ClaudeSessions.configFolders.map({ $0 + "/sessions" }) {
            watch(folder)
        }
    }

    /// Watches a folder of chat records.
    ///
    /// Claude Code makes its sessions folder with its first chat, which can come after the hub
    /// starts: until then the folder above it is watched, and the sessions folder once it appears.
    private func watch(_ folder: String) {
        let descriptor = open(folder, O_EVTONLY)
        if descriptor >= 0 {
            addWatcher(descriptor) { [weak self] _ in self?.updateApps(isStarting: false) }
            return
        }
        let parent = open(URL(filePath: folder).deletingLastPathComponent().path, O_EVTONLY)
        guard parent >= 0 else { return }
        addWatcher(parent) { [weak self] source in
            guard let self, FileManager.default.fileExists(atPath: folder) else { return }
            source.cancel()
            watch(folder)
            updateApps(isStarting: false)
        }
    }

    /// Runs `changed` on the hub's queue each time the folder open at `descriptor` changes.
    ///
    /// Once the hub has stopped, the folder is not watched.
    private func addWatcher(_ descriptor: Int32, changed: @escaping (DispatchSourceFileSystemObject) -> Void) {
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: .write,
            queue: queue
        )
        source.setEventHandler { [unowned source] in changed(source) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        chatsWatchers.withLock { watchers in
            guard watchers != nil else { return source.cancel() }
            watchers?.append(source)
        }
    }

    /// Takes reports from the apps of the open chats and of chats before them, and the ones given on
    /// the command line.
    ///
    /// Apps a chat worked on before stay watched after it closes, so their reports still arrive and
    /// can start a new chat. When they change after the start, looks for the new apps on phones and
    /// simulators.
    func updateApps(isStarting: Bool) {
        if !localOnly { noteClaudeChats() }
        let open = Chats.removeClosedChats(paths).flatMap(\.bundleIDs)
        let apps = Array(Set(fixedApps + open + ProjectHistory.all(paths).keys)).sorted()
        let changed = state.withLock { state in
            defer { state.currentApps = apps }
            return state.currentApps != apps
        }
        guard changed, !isStarting else { return }
        log(apps.isEmpty ? "No chats open" : "Taking reports from \(apps.joined(separator: ", "))")
        // New apps' simulator folders to watch and phones to give the address to; discovery
        // rescans the simulators too.
        queue.async { self.discover(includingNewApps: true) }
    }

    /// Notes the apps open Claude Code chats work on, so the hub watches them.
    ///
    /// Other agents' chats note theirs when they register. A new chat for one of these apps starts
    /// with the agent used last, so apps not noted since the chat was last active are written too.
    private func noteClaudeChats() {
        let known = ProjectHistory.all(paths)
        for session in claudeChats() {
            let new = ChatDirectory.apps.bundleIDs(in: session.folder).filter {
                known[$0].map { $0.usedAt < session.updatedAt } ?? true
            }
            guard !new.isEmpty else { continue }
            let chat = ChatRecord(
                id: ChatID.make(.claude, session.id),
                agent: Agent.claude.rawValue,
                folder: session.folder,
                bundleIDs: new,
                pid: getpid(),
                registeredAt: .now,
                lastActiveAt: session.updatedAt
            )
            do {
                try ProjectHistory.note(chat, paths: paths)
            } catch {
                log("Couldn't note the apps of the Claude Code chat \(session.id): \(error.localizedDescription)")
            }
        }
    }

    /// Xcode built `bundleID` for iPhones, or some app when nil: once Xcode has likely installed
    /// it, the paired phones that didn't have it are looked at again, so a first install gets the
    /// hub's address in a minute or two.
    ///
    /// Each new build of the app moves the looks to after it.
    func appWasBuiltForPhones(_ bundleID: String?) {
        if let bundleID, !apps.contains(bundleID) { return }
        let build = state.withLock { state in
            state.builds[bundleID, default: 0] += 1
            return state.builds[bundleID, default: 0]
        }
        for (index, delay) in Self.looksAfterBuild.enumerated() {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, state.withLock({ !$0.isStopping && $0.builds[bundleID] == build }) else { return }
                // Once per build, however many changes it made.
                if index == 0 {
                    log("Xcode built \(bundleID ?? "an app") for iPhones; looking for it on the paired phones")
                }
                for link in state.withLock({ Array($0.links.values) }) {
                    link.lookAgain(for: bundleID)
                }
            }
        }
    }

    private func link(for phone: Devicectl.Phone) -> PhoneLink {
        state.withLock { state in
            if let link = state.links[phone.udid] { return link }
            let link = PhoneLink(phone: phone, hub: self)
            state.links[phone.udid] = link
            return link
        }
    }

    /// Some phone on the network woke up.
    func phoneDidWake() {
        for link in state.withLock({ Array($0.links.values) }) {
            link.phoneDidWake()
        }
    }

    // MARK: - Offers from apps

    /// The key of one app on one device, in state.json and tokens.json.
    private static func key(device: String, bundleID: String) -> String {
        "\(device)|\(bundleID)"
    }

    /// The token for an app on a phone.
    ///
    /// Made once and kept, so the address the app has stays good when the hub restarts.
    func issueToken(device: String, bundleID: String) -> String {
        state.withLock { state in
            let key = Self.key(device: device, bundleID: bundleID)
            if let token = state.tokens[key] { return token }
            // The system's generator is cryptographically secure and can't fail.
            var generator = SystemRandomNumberGenerator()
            let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
                .joined()
            state.tokens[key] = token
            queueWrite(.tokens, in: &state)
            return token
        }
    }

    /// The hub's reply to an app saying who it is: proof that it holds the app's token, made with
    /// the app's random value and `nonce`, the hub's own for this connection.
    func challenge(_ hello: HubMessage.Hello, nonce: String) -> HubMessage.Challenge {
        guard let token = state.withLock({ $0.tokens[Self.key(device: hello.device, bundleID: hello.bundleID)] })
        else {
            log("Turned down \(hello.bundleID) from \(phoneName(hello.device)): this hub never gave it an address")
            return HubMessage.Challenge(
                nonce: nonce,
                refused: "The app needs this Mac's address again; it gets it the next time Xcode can reach the phone."
            )
        }
        // Only from an app this hub gave an address. The update installs the latest release, never
        // the version the app names.
        if let kit = hello.version, Update.isNewer(kit, than: Update.version) { whenKitIsNewer?(kit) }
        let nonces = HubMessage.Nonces(app: hello.nonce, hub: nonce)
        return HubMessage.Challenge(nonce: nonce, proof: HubMessage.proof(.hub, token: token, nonces: nonces))
    }

    /// True when `proof` shows the app holds the token this hub gave it, on the connection whose
    /// random values are `nonces`.
    private func isProven(device: String, bundleID: String, proof: String, nonces: HubMessage.Nonces) -> Bool {
        guard let token = state.withLock({ $0.tokens[Self.key(device: device, bundleID: bundleID)] }) else {
            return false
        }
        return Self.constantTimeEquals(HubMessage.proof(.app, token: token, nonces: nonces), proof)
    }

    /// The hub's answer to an app's offer: the reports to send now, and the ones the app can stop
    /// offering.
    ///
    /// Only an app that was given this hub's address, and so is on a phone paired with this Mac,
    /// can deliver.
    func answerNow(_ offer: HubMessage.Offer, nonces: HubMessage.Nonces) -> HubMessage.Answer {
        guard isProven(device: offer.device, bundleID: offer.bundleID, proof: offer.proof, nonces: nonces) else {
            let known = state.withLock { $0.tokens[Self.key(device: offer.device, bundleID: offer.bundleID)] != nil }
            log(
                "Turned down \(offer.bundleID) from \(phoneName(offer.device)): \(known ? "it didn't prove it holds its token" : "this hub never gave it an address")"
            )
            return HubMessage.Answer(
                want: [],
                delivered: [],
                refused: "The app needs this Mac's address again; it gets it the next time Xcode can reach the phone."
            )
        }
        // Report IDs become folder names in the inbox.
        guard offer.reports.allSatisfy({ Self.isSafeName($0.id) }) else {
            log("Turned down \(offer.bundleID) from \(phoneName(offer.device)): a report name it can't use")
            return HubMessage.Answer(want: [], delivered: [], refused: "Report names")
        }
        let finished = offer.reports.map { FinishedReport(id: $0.id, finishedAt: $0.finishedAt) }
        let want = reportIDsToCopy(device: offer.device, bundleID: offer.bundleID, finished: finished)
        log(
            "\(phoneName(offer.device)) offered \(offer.reports.count) of \(offer.bundleID)'s reports; \(want.isEmpty ? "the Mac has them all" : "taking \(want.count)")"
        )
        return HubMessage.Answer(
            want: want,
            delivered: settledReportIDs(device: offer.device, bundleID: offer.bundleID, finished: finished)
        )
    }

    /// The chats a report from this app can go to, for the phone to show before the user sends.
    func chatsNow(_ request: HubMessage.ChatsRequest, nonces: HubMessage.Nonces) -> HubMessage.ChatList {
        guard isProven(device: request.device, bundleID: request.bundleID, proof: request.proof, nonces: nonces) else {
            log(
                "Turned down \(request.bundleID)'s question about chats from \(phoneName(request.device)): it didn't prove it holds its token"
            )
            return HubMessage.ChatList(agents: [], chats: [], refused: "The app needs this Mac's address again.")
        }
        var result = ChatDirectory.list(bundleID: request.bundleID, sourceFile: request.sourceFile, paths: paths)
        if let target = state.withLock({ $0.firstReport }),
            target.matches(device: request.device, bundle: request.bundleID)
        {
            result.firstReportChatID = target.suggestedChat(in: result, source: request.sourceFile)
            if let selected = result.firstReportChatID, request.firstReportChatID == selected {
                state.withLock {
                    if $0.firstReport == target { $0.reportConnection = .previewRequested }
                }
            }
        }
        return result
    }

    /// Files a report the hub asked for.
    ///
    /// Throws, after logging why, when it can't be filed.
    func storeNow(_ upload: HubMessage.Upload, offeredIn offer: HubMessage.Offer, viaTailscale: Bool = false) throws {
        let total = upload.files.values.reduce(0) { $0 + $1.count }
        guard Self.isSafeName(upload.id), upload.files.keys.allSatisfy(Self.isSafeName), total <= Self.largestReport,
            upload.files["report.json"] != nil
        else {
            log(
                "Couldn't use report \(upload.id) of \(offer.bundleID): missing its report.json, a file name it can't use, or over \(Self.largestReport / 1_000_000) MB"
            )
            throw FilingError.unusableUpload
        }
        let source = ReportSource(
            kind: .phone,
            device: offer.device,
            deviceName: phoneName(offer.device),
            bundleID: offer.bundleID,
            reportID: upload.id,
            receivedAt: .now,
            viaTailscale: viaTailscale ? true : nil
        )
        try receive(source) { destination in
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for (name, data) in upload.files { try data.write(to: destination.appending(path: name)) }
        }
    }

    /// Why a report wasn't filed, beyond the file system's own errors.
    enum FilingError: Error {
        /// No report.json, a file name the hub can't use, or too big.
        case unusableUpload
        /// The hub is stopping; the report is offered again to the next hub.
        case stopping
    }

    // Connections are served from Swift tasks, which must never block their thread: these run
    // the blocking work above on the hub's own queues and resume when it's done.

    /// `answerNow`, on the inbox queue.
    func answer(_ offer: HubMessage.Offer, nonces: HubMessage.Nonces) async -> HubMessage.Answer {
        await withCheckedContinuation { continuation in
            inbox.async { continuation.resume(returning: self.answerNow(offer, nonces: nonces)) }
        }
    }

    /// `chatsNow`, on the directory queue.
    func chats(_ request: HubMessage.ChatsRequest, nonces: HubMessage.Nonces) async -> HubMessage.ChatList {
        await withCheckedContinuation { continuation in
            directory.async { continuation.resume(returning: self.chatsNow(request, nonces: nonces)) }
        }
    }

    /// `storeNow`, on the inbox queue.
    func store(_ upload: HubMessage.Upload, offeredIn offer: HubMessage.Offer, viaTailscale: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            inbox.async {
                continuation.resume(
                    with: Result { try self.storeNow(upload, offeredIn: offer, viaTailscale: viaTailscale) }
                )
            }
        }
    }

    /// `settledReportIDs`, on the inbox queue, after the uploads before it.
    func settledReportIDs(device: String, bundleID: String, finished: [FinishedReport]) async -> [String] {
        await withCheckedContinuation { continuation in
            inbox.async {
                continuation.resume(
                    returning: self.settledReportIDs(device: device, bundleID: bundleID, finished: finished)
                )
            }
        }
    }

    /// A report bigger than this isn't taken: a phone screen's snapshot is about 100 KB.
    ///
    /// The app checks its reports against the same size, `ReportStore.largestReport`, before
    /// sending.
    static let largestReport = 50_000_000

    private func phoneName(_ udid: String) -> String {
        state.withLock { $0.links[udid]?.phone.name } ?? "A phone"
    }

    // MARK: - Tailscale check

    /// The latest Tailscale check of each paired phone, by UDID.
    func tailscaleChecks() -> [String: TailscaleCheck] {
        state.withLock { $0.tailscaleChecks }
    }

    /// Opens a watched app on the phone over Xcode's device link and asks it to check that it
    /// reaches the Mac over Tailscale.
    ///
    /// The app answers through the listener, in `checkArrived`. An app that hasn't answered after
    /// `TailscaleCheck.timeout` fails the check. A check under way is left to finish.
    func checkTailscale(phone udid: String) {
        let id = String(HubMessage.nonce().prefix(16))
        // Nil when a check is under way, or when no app can be opened, which ends this one at once.
        let bundleID: String? = state.withLock { state in
            if state.tailscaleChecks[udid]?.result == .checking { return nil }
            guard case .ready(let apps) = state.phoneStates[udid]?.phoneState, let app = apps.sorted().first else {
                state.tailscaleChecks[udid] = TailscaleCheck(id: id, result: .failed(.noApp), at: .now)
                return nil
            }
            state.tailscaleChecks[udid] = TailscaleCheck(id: id, bundleID: app, result: .checking, at: .now)
            return app
        }
        guard let bundleID else { return }
        let name = phoneName(udid)
        log("Opening \(bundleID) on \(name) to check Tailscale")
        checks.async { [self] in
            if let error = devicectl.launch(bundleID, on: udid, environment: [TailscaleCheck.variable: id]) {
                log("Couldn't open \(bundleID) on \(name) to check Tailscale: \(error)")
                finishCheck(udid, id: id, with: .failed(.couldNotOpen))
                return
            }
            checks.asyncAfter(deadline: .now() + TailscaleCheck.timeout) { [self] in
                if finishCheck(udid, id: id, with: .failed(.noAnswer)) {
                    log("\(bundleID) on \(name) didn't answer the Tailscale check")
                }
            }
        }
    }

    /// Ends the check `id` of the phone with `result`, unless it already ended or another started.
    ///
    /// Returns whether it ended it.
    @discardableResult
    private func finishCheck(_ udid: String, id: String, with result: TailscaleCheck.Result) -> Bool {
        state.withLock { state in
            guard let check = state.tailscaleChecks[udid], check.id == id, check.result == .checking else {
                return false
            }
            state.tailscaleChecks[udid] = TailscaleCheck(id: id, bundleID: check.bundleID, result: result, at: .now)
            return true
        }
    }

    /// An app the hub opened to check Tailscale says how it went.
    ///
    /// The check passes only when the app's connection came over Tailscale. An app that answers
    /// over a local address couldn't reach the Mac's Tailscale address.
    func checkArrived(
        _ request: HubMessage.CheckRequest,
        nonces: HubMessage.Nonces,
        overTailscale: Bool
    ) -> HubMessage.CheckReply {
        let name = phoneName(request.device)
        guard isProven(device: request.device, bundleID: request.bundleID, proof: request.proof, nonces: nonces) else {
            log("Turned down \(request.bundleID)'s Tailscale check from \(name): it didn't prove it holds its token")
            return HubMessage.CheckReply(refused: "The app needs this Mac's address again.")
        }
        let result: TailscaleCheck.Result = overTailscale ? .reached : .failed(.unreachable)
        state.withLock { state in
            state.tailscaleChecks[request.device] = TailscaleCheck(
                id: request.id,
                bundleID: request.bundleID,
                result: result,
                at: .now
            )
        }
        log(
            overTailscale
                ? "\(request.bundleID) on \(name) reached this Mac over Tailscale"
                : "\(request.bundleID) on \(name) couldn't reach this Mac over Tailscale"
        )
        return HubMessage.CheckReply()
    }

    /// File and report names: letters, digits, dots, dashes and underscores, not starting with a dot.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".")
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
    }

    /// Compares proofs in time that doesn't depend on where they differ.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The Mac's IPv4 addresses on its local networks, then its `.local` name, which keeps working
    /// when the address changes and is the only way to reach the Mac on an IPv6-only network.
    ///
    /// None while no Wi-Fi or Ethernet link has a network address, only self-assigned ones, since
    /// phones can't reach the Mac by any of them then.
    static func addresses() -> [String] {
        var found: [String] = []
        var isOnNetwork = false
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            defer { freeifaddrs(list) }
            for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
                let interface = pointer.pointee
                let flags = Int32(interface.ifa_flags)
                let name = String(cString: interface.ifa_name)
                // Wi-Fi and Ethernet, not VPN tunnels or AirDrop's own links.
                guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0, name.hasPrefix("en"),
                    let address = interface.ifa_addr
                else { continue }
                if address.pointee.sa_family == UInt8(AF_INET6) {
                    let ipv6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    if Self.isOnNetwork(ipv6) { isOnNetwork = true }
                    continue
                }
                guard address.pointee.sa_family == UInt8(AF_INET) else { continue }
                let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard Self.isOnNetwork(ipv4) else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    address,
                    socklen_t(address.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    found.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
                    isOnNetwork = true
                }
            }
        }
        // The name the Mac answers to over Bonjour, as set in Sharing settings.
        if isOnNetwork, let name = SCDynamicStoreCopyLocalHostName(nil) as String? { found.append("\(name).local") }
        return found
    }

    /// The Mac's Tailscale address, which a phone on the same tailnet reaches from any network.
    ///
    /// Nil while Tailscale isn't installed or isn't connected.
    static func tailscaleAddress() -> String? {
        RemoteHubAddress.tailscale(among: tunnelAddresses())
    }

    /// The addresses of the Mac's tunnel interfaces, which VPNs such as Tailscale make.
    private static func tunnelAddresses() -> [RemoteHubAddress.InterfaceAddress] {
        var found: [RemoteHubAddress.InterfaceAddress] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            let name = String(cString: interface.ifa_name)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, name.hasPrefix("utun"),
                let address = interface.ifa_addr,
                [UInt8(AF_INET), UInt8(AF_INET6)].contains(address.pointee.sa_family)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    address,
                    socklen_t(address.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                    == 0
            else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            found.append(RemoteHubAddress.InterfaceAddress(interface: name, address: text))
        }
        return found
    }

    /// Whether an IPv6 address comes from a network rather than only from the link being up: every
    /// active interface has a link-local address (fe80::/10), with or without a network.
    static func isOnNetwork(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        let isLinkLocal = bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
        return !isLinkLocal && bytes != Array(repeating: 0, count: 16)
    }

    /// Whether an IPv4 address comes from a network: a self-assigned one (169.254/16), such as
    /// on Ethernet with no DHCP server, can't be reached from a phone on the local Wi-Fi.
    static func isOnNetwork(_ address: in_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        let isLinkLocal = bytes[0] == 169 && bytes[1] == 254
        return !isLinkLocal && bytes != [0, 0, 0, 0]
    }

    // MARK: - Delivery

    /// The finished reports from one app on one device still to copy.
    ///
    /// A phone offers only reports the Mac hasn't confirmed, and a simulator's reports without the
    /// delivered mark are the same, so every one is taken, including those sent before this hub
    /// first saw the app. Changes nothing.
    func reportIDsToCopy(device: String, bundleID: String, finished: [FinishedReport]) -> [String] {
        state.withLock {
            ($0.sources[Self.key(device: device, bundleID: bundleID)] ?? SourceState()).reportIDsToCopy(from: finished)
        }
    }

    /// The offered reports the app can stop offering.
    func settledReportIDs(device: String, bundleID: String, finished: [FinishedReport]) -> [String] {
        state.withLock {
            $0.sources[Self.key(device: device, bundleID: bundleID)]?.settledReportIDs(in: finished) ?? []
        }
    }

    /// Files a report in the inbox. `copy` fills a folder that doesn't exist yet; the report
    /// appears in the inbox only once it's complete, with its source.json.
    ///
    /// The same report can arrive twice at once, such as from two offers sent back to back. Each
    /// copy fills its own folder, and the first to finish is the one filed; the others are dropped.
    ///
    /// Throws, after logging why, when it couldn't be filed; then nothing is left in the inbox and
    /// the report isn't counted as delivered, so it's offered again.
    func receive(_ source: ReportSource, copy: (_ destination: URL) throws -> Void) throws {
        let folder = paths.inbox.appending(path: source.bundleID, directoryHint: .isDirectory)
        let name = Inbox.folderName(reportID: source.reportID, device: source.device)
        let incoming = folder.appending(
            path: Inbox.incomingPrefix + name + "-" + UUID().uuidString,
            directoryHint: .isDirectory
        )
        let destination = folder.appending(path: name, directoryHint: .isDirectory)
        let key = Self.key(device: source.device, bundleID: source.bundleID)
        let filingKey = key + "|" + source.reportID
        let files = FileManager.default
        let started = Date.now
        guard !state.withLock({ $0.isStopping }) else {
            log("Didn't file report \(source.reportID) of \(source.bundleID): the hub is stopping")
            throw FilingError.stopping
        }
        // The menu bar app has no window, so App Nap would slow filing a report the user just sent.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Filing a report from a device"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }
        // Whatever happens, this attempt's own folder doesn't stay.
        defer { try? files.removeItem(at: incoming) }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try copy(incoming)
            try HubPaths.encoder.encode(source).write(to: incoming.appending(path: Inbox.sourceFile))
        } catch {
            log(
                "Couldn't file report \(source.reportID) of \(source.bundleID) from \(source.deviceName): \(error.localizedDescription)"
            )
            throw error
        }
        // Another copy of this report was filed, or is being filed, first.
        let isFirst = state.withLock { state in
            guard state.sources[key]?.delivered.contains(source.reportID) != true else { return false }
            return state.filing.insert(filingKey).inserted
        }
        guard isFirst else { return }
        do {
            // Left by an attempt whose filing wasn't recorded, such as one cut short by a crash.
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.moveItem(at: incoming, to: destination)
        } catch {
            state.withLock { _ = $0.filing.remove(filingKey) }
            log(
                "Couldn't file report \(source.reportID) of \(source.bundleID) from \(source.deviceName): \(error.localizedDescription)"
            )
            throw error
        }
        state.withLock { state in
            state.filing.remove(filingKey)
            state.sources[key, default: SourceState()].delivered.append(source.reportID)
            queueWrite(.state, in: &state)
        }
        log(
            String(
                format: "Received %@ from %@ (%@) in %.2f s",
                source.reportID,
                source.deviceName,
                source.bundleID,
                Date.now.timeIntervalSince(started)
            )
        )
        handoff?.reportDidArrive(at: destination, source: source)
    }

    // MARK: - Status

    /// File reads and network access happen in the Mac app that receives reports.
    private func doctorReply(_ request: DoctorConnection.Request) -> DoctorConnection.Reply {
        let isMacApp =
            Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier == HubProcess.appBundleID
        guard isMacApp else {
            return DoctorConnection.Reply(id: request.id, pid: getpid(), isMacApp: false, checks: [])
        }
        let project = URL(filePath: request.project).standardizedFileURL
        var error: Error?
        let ids = ProjectApps.bundleIDs(in: project, onReadError: { if error == nil { error = $0 } })
        var checks = [DoctorRuntime.projectCheck(project, bundleIDs: ids, error: error)]
        checks.append(DoctorRuntime.storageCheck(paths: paths))
        checks.append(DoctorRuntime.networkCheck())
        if !ids.isEmpty, error == nil {
            checks.append(DoctorRuntime.destinationCheck(project: project, bundleIDs: ids, agent: request.agent))
        }
        return DoctorConnection.Reply(id: request.id, pid: getpid(), isMacApp: true, checks: checks)
    }

    /// Records where a phone stands, for the panel and `redline status`.
    func phoneDidChange(_ phone: Devicectl.Phone, state phoneState: PhoneState) {
        let phone = HubStatus.Phone(
            name: phone.name,
            udid: phone.udid,
            state: phoneState.description,
            model: phone.model.isEmpty ? nil : phone.model,
            phoneState: phoneState
        )
        state.withLock { state in
            // A pass that changes nothing writes nothing.
            guard state.phoneStates.updateValue(phone, forKey: phone.udid) != phone else { return }
            queueWrite(.status, in: &state)
        }
    }

    /// What the hub is doing now, as `status` and the menu bar panel show it.
    ///
    /// Memory only.
    func statusSnapshot() -> HubStatus {
        let containers = simulators?.containerCount ?? 0
        return state.withLock { state in
            HubStatus(
                pid: getpid(),
                startedAt: startedAt,
                apps: state.currentApps,
                fixedApps: fixedApps,
                hosts: state.hosts,
                remoteHost: state.remoteHost,
                port: HubListener.port,
                phones: state.phoneStates.values.sorted { $0.name < $1.name },
                simulatorContainers: containers
            )
        }
    }

    /// The simulators with a watched app installed.
    func watchedSimulators() -> Set<String> {
        simulators?.simulatorIDs ?? []
    }

    /// Phones no longer paired leave the status, and their links stop giving them the address.
    ///
    /// A link's state goes once the try it has in progress is over, so that try can't bring it
    /// back.
    func forgetPhones(except paired: Set<String>) {
        let unpaired = state.withLock { state in
            let gone = state.links.filter { !paired.contains($0.key) }
            for udid in gone.keys { state.links[udid] = nil }
            for udid in state.phoneStates.keys where !paired.contains(udid) && gone[udid] == nil {
                state.phoneStates[udid] = nil
            }
            return Array(gone.values)
        }
        for link in unpaired {
            link.unpair { [weak self] in
                guard let self else { return }
                let udid = link.phone.udid
                // Paired again meanwhile: the new link's state stays.
                state.withLock { state in
                    if state.links[udid] == nil { state.phoneStates[udid] = nil }
                }
                writeStatus()
            }
        }
        writeStatus()
    }

    /// Saves the status for `redline status` and a panel in another process.
    func writeStatus() {
        state.withLock { queueWrite(.status, in: &$0) }
    }

    // MARK: - Persistence

    /// Queues a write of `file` while the lock is held, so writes land in the order the state
    /// changed.
    ///
    /// At most one write per file waits; it saves the newest state when it runs.
    private func queueWrite(_ file: SavedFile, in state: inout State) {
        guard state.queuedWrites.insert(file).inserted else { return }
        writer.async { self.save(file) }
    }

    /// Runs on `writer`: takes the newest state under the lock, then encodes and writes it outside.
    private func save(_ file: SavedFile) {
        dispatchPrecondition(condition: .onQueue(writer))
        let encoder = HubPaths.encoder
        let url: URL
        do {
            switch file {
            case .state:
                url = paths.state
                let sources = state.withLock { state in
                    state.queuedWrites.remove(.state)
                    return state.sources
                }
                try encoder.encode(sources).write(to: url, options: .atomic)
            case .tokens:
                url = paths.tokens
                let tokens = state.withLock { state in
                    state.queuedWrites.remove(.tokens)
                    return state.tokens
                }
                try encoder.encode(tokens).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            case .status:
                url = paths.status
                state.withLock { _ = $0.queuedWrites.remove(.status) }
                try encoder.encode(statusSnapshot()).write(to: url, options: .atomic)
            }
        } catch {
            log("Couldn't save \(file): \(error.localizedDescription)")
        }
    }

    // MARK: - Logging

    /// Writes a line, with the time, to standard output and hub.log.
    func log(_ message: String) {
        let line = Data("\(Date.now.formatted(.iso8601)) \(message)\n".utf8)
        try? FileHandle.standardOutput.write(contentsOf: line)
        writer.async { self.appendToLog(line) }
    }

    /// Runs on `writer`: appends one line to hub.log with a single write, moving the log to
    /// hub.log.1 once it passes `largestLog`.
    private func appendToLog(_ line: Data) {
        dispatchPrecondition(condition: .onQueue(writer))
        if logDescriptor < 0 {
            logDescriptor = open(paths.log.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
            guard logDescriptor >= 0 else { return }
        }
        _ = line.withUnsafeBytes { write(logDescriptor, $0.baseAddress, $0.count) }
        if lseek(logDescriptor, 0, SEEK_END) > Self.largestLog {
            close(logDescriptor)
            logDescriptor = -1
            let old = paths.hub.appending(path: "hub.log.1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: paths.log, to: old)
        }
    }
}
#endif
