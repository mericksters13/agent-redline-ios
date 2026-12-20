#if os(macOS)
import Foundation
import Synchronization

/// What the dashboard shows, read from the hub and its inbox.
@MainActor
@Observable
final class HubWindowModel {
    /// A device row in the dashboard: a paired phone or a running simulator.
    struct DeviceRow: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        /// "iPhone 17 Pro", or "Simulator".
        var kind: String
        var state: String
        var lastReport: Date?
        /// Ready to send reports.
        ///
        /// A paired phone that isn't still shows, dimmed, with why.
        var isActive = true
        var isSimulator: Bool { kind == "Simulator" }
    }

    /// A note, numbered as on the phone.
    struct Note: Equatable, Sendable {
        var number: Int
        var text: String
    }

    /// A report row in the dashboard.
    struct ReportRow: Identifiable, Equatable, Sendable {
        var id: String
        var folder: URL
        var device: String
        var receivedAt: Date
        /// Sent over Tailscale, from a phone away from the Mac's network.
        var viaTailscale = false
        var agent: String
        var chat: String
        var isWaiting: Bool
        var thumbnail: URL?
        var notes: [Note]
    }

    /// Everything one refresh reads, off the main actor.
    struct HubState: Sendable {
        var status: HubStatus
        var reports: [ReportRow]
        /// When each device last sent a report, from every report in the inbox.
        var lastReport: [String: Date]
        /// The devices whose last report came over Tailscale.
        var lastReportOverTailscale: Set<String> = []
        var simulators: [(udid: String, name: String)]
        /// The latest Tailscale check of each paired phone.
        var tailscaleChecks: [String: TailscaleCheck] = [:]
        var isTailscaleInstalled = false
    }

    private(set) var devices: [DeviceRow] = []
    private(set) var reports: [ReportRow] = []
    /// The agents installed on this Mac, from the last check; none before the first check knows
    /// which are installed.
    private(set) var agents: [AgentRow] = []
    /// Where apps reach the hub, as the header says it.
    private(set) var reach = "Starting"
    /// The Tailscale row: whether reports reach this Mac from other networks, and what to do next.
    private(set) var tailscale = TailscaleSetup.row(mac: .notInstalled, phones: [])
    private let hub: Hub
    /// The refresh under way; one at a time, cancelled when the dashboard closes.
    private var refreshing: Task<Void, Never>?
    /// The check of the agents under way; one at a time.
    private var checking: Task<Void, Never>?
    /// When the last check of the agents finished.
    private var checkedAt: ContinuousClock.Instant?
    var checkedAgents: Bool { checkedAt != nil }

    init(hub: Hub) {
        self.hub = hub
    }

    /// Refresh while the page is visible, at most one read at a time.
    func observe(checkConnections: Bool) async {
        while !Task.isCancelled {
            refresh()
            if checkConnections { checkAgents() }
            do { try await Task.sleep(for: .seconds(2)) } catch { break }
        }
    }

    private(set) var updatingReports = false
    var removalMessage: String?

    func prepareRemoval(row: ReportRow? = nil, before cutoff: Date? = nil) async -> [Inbox.Removal] {
        guard !updatingReports else { return [] }
        updatingReports = true
        defer { updatingReports = false }
        let paths = hub.paths
        let items = await Task.detached(priority: .userInitiated) { () -> [Inbox.Removal] in
            guard let row else { return Inbox.deliveredReports(in: paths, before: cutoff) }
            guard let item = Inbox.Removal(row.folder, paths: paths), item.receivedAt == row.receivedAt else {
                return []
            }
            return [item]
        }.value
        if items.isEmpty {
            removalMessage =
                row == nil
                ? "No delivered reports match this selection."
                : "This report changed or is still being delivered. It stayed in the inbox."
        }
        return items
    }

    func trashReports(_ selection: [Inbox.Removal]) {
        guard !selection.isEmpty, !updatingReports else { return }
        updatingReports = true
        stopRefreshing()
        let paths = hub.paths
        Task {
            let moved = await Task.detached(priority: .userInitiated) {
                Inbox.moveToTrash(selection, paths: paths)
            }.value
            ReportWindows.closeRemoved(moved)
            reports.removeAll { moved.contains($0.folder) }
            let kept = selection.count - moved.count
            if kept > 0 {
                removalMessage =
                    "Moved \(moved.count) to Trash. \(kept) stayed in the inbox. Check delivery and file access."
            }
            updatingReports = false
            refresh()
        }
    }

    func stopRefreshing() {
        refreshing?.cancel()
        refreshing = nil
    }

    /// Reads the hub and the inbox off the main actor, then shows the result in one step.
    ///
    /// A refresh still running when the next is due is left to finish, so results never land out of
    /// order.
    func refresh() {
        guard refreshing == nil, !updatingReports else { return }
        let hub = hub
        refreshing = Task {
            let state = await Self.loadState(hub: hub)
            // stopRefreshing cancels this task and clears the handle itself; a cancelled task must not
            // clear the handle of a newer refresh started after the dashboard reopened.
            guard !Task.isCancelled else { return }
            refreshing = nil
            apply(state)
        }
    }

    /// How long the dashboard shows a check of the agents before it opens with a new one.
    static let agentCheckInterval = Duration.seconds(30)

    /// Checks off the main actor whether reports can reach each agent's chats, unless a check is
    /// under way or the last one finished less than `agentCheckInterval` ago.
    ///
    /// The dashboard shows the last check meanwhile, and before the first, a row for each agent saying
    /// it is checking. Closing the dashboard doesn't cancel a check: it ends on its own within half a
    /// minute, and the dashboard shows it when it opens next.
    func checkAgents() {
        guard checking == nil else { return }
        if let checkedAt, checkedAt.duration(to: .now) < Self.agentCheckInterval { return }
        checking = Task {
            let installed = await Self.loadInstalledAgents()
            // Rows from the start, so the section doesn't appear later and move the reports under
            // the pointer.
            if agents.isEmpty, !installed.isEmpty {
                agents = installed.map { AgentRow($0, state: "Checking", health: .checking) }
            }
            let rows = await Self.loadAgentRows(installed)
            checking = nil
            checkedAt = .now
            if rows != agents { agents = rows }
        }
    }

    private func apply(_ state: HubState) {
        let last = state.lastReport
        let phones = state.status.phones.map {
            let isAway = Self.isAwayOnTailscale(
                $0,
                lastReportOverTailscale: state.lastReportOverTailscale.contains($0.udid)
            )
            return DeviceRow(
                id: $0.udid,
                name: $0.name,
                kind: $0.model ?? "iPhone",
                state: isAway ? "Away, sends over Tailscale" : Self.phoneState($0),
                lastReport: last[$0.udid],
                isActive: isAway || ($0.phoneState?.isReady ?? $0.state.hasPrefix("Ready"))
            )
        }
        let simulators = state.simulators.map {
            DeviceRow(id: $0.udid, name: $0.name, kind: "Simulator", state: "Running", lastReport: last[$0.udid])
        }
        // Ready phones and running simulators first, then paired phones that can't take reports now.
        // Only what changed is set, so the dashboard redraws only when something did.
        let newDevices = phones.filter(\.isActive) + simulators + phones.filter { !$0.isActive }
        if newDevices != devices { devices = newDevices }
        let newReports = state.reports
        if newReports != reports { reports = newReports }
        let newReach = Self.reach(state.status)
        if newReach != reach { reach = newReach }
        let newTailscale = Self.tailscaleRow(state)
        if newTailscale != tailscale { tailscale = newTailscale }
    }

    /// The Tailscale row, from the Mac's Tailscale address, each phone's check and where each phone's
    /// last report came from.
    nonisolated static func tailscaleRow(_ state: HubState) -> TailscaleSetup.Row {
        let mac = TailscaleSetup.Mac(isInstalled: state.isTailscaleInstalled, address: state.status.remoteHost)
        let phones = state.status.phones.map {
            TailscaleSetup.Phone(
                udid: $0.udid,
                name: $0.name,
                status: TailscaleSetup.PhoneStatus(
                    check: state.tailscaleChecks[$0.udid],
                    lastReportOverTailscale: state.lastReportOverTailscale.contains($0.udid)
                )
            )
        }
        return TailscaleSetup.row(mac: mac, phones: phones)
    }

    /// Does what the Tailscale row's button says.
    func perform(_ action: TailscaleSetup.Row.Action) {
        switch action {
        case .setUp:
            TailscaleSetupWindow.show(hub: hub)
        case .openTailscale:
            TailscaleApp.open()
        case .check(let udid):
            hub.checkTailscale(phone: udid)
            refresh()
        }
    }

    /// Where apps reach the hub, from its latest status.
    ///
    /// None once the Mac leaves its networks, so the dashboard never shows an address apps can't use.
    /// With Tailscale connected, it says so in place of the port, which never changes.
    nonisolated static func reach(_ status: HubStatus) -> String {
        guard let host = status.hosts.first else {
            return status.remoteHost == nil
                ? "Not on a network, so apps can't reach it" : "Apps reach it over Tailscale"
        }
        guard status.remoteHost != nil else { return "Apps reach it at \(host) · port \(status.port)" }
        return "Apps reach it at \(host) and over Tailscale"
    }

    /// Whether a phone is away from the Mac's network and still sends: Xcode's device link can't
    /// reach it, and its last report came over Tailscale.
    ///
    /// The device link and Tailscale are separate routes, so "Not reachable" alone would say that
    /// such a phone can't send reports while they arrive.
    nonisolated static func isAwayOnTailscale(_ phone: HubStatus.Phone, lastReportOverTailscale: Bool) -> Bool {
        guard lastReportOverTailscale, case .unreachable = phone.phoneState else { return false }
        return true
    }

    /// Where refreshes read the inbox and run simctl, which block.
    private nonisolated static let loader = DispatchQueue(label: "Redline.panel.loader", qos: .userInitiated)

    /// Runs off the main actor.
    @concurrent
    nonisolated static func loadState(hub: Hub) async -> HubState {
        await withCheckedContinuation { continuation in
            loader.async {
                let status = hub.statusSnapshot()
                let watched = hub.watchedSimulators()
                let (reports, lastReport, overTailscale) = readReports(paths: hub.paths)
                let simulators = fetchBootedSimulators().filter { watched.contains($0.udid) }
                continuation.resume(
                    returning: HubState(
                        status: status,
                        reports: reports,
                        lastReport: lastReport,
                        lastReportOverTailscale: overTailscale,
                        simulators: simulators,
                        tailscaleChecks: hub.tailscaleChecks(),
                        isTailscaleInstalled: TailscaleApp.url() != nil
                    )
                )
            }
        }
    }

    /// A phone's state as the dashboard shows it, short.
    nonisolated static func phoneState(_ phone: HubStatus.Phone) -> String {
        if let state = phone.phoneState { return state.shortDescription }
        // Saved by an earlier hub, as text only.
        let state = phone.state
        if state.hasPrefix("Ready") { return "Ready" }
        if state.hasPrefix("Not reachable") { return "Not reachable" }
        if state.hasPrefix("None of the watched apps") { return "No watched app installed" }
        return state
    }

    /// The sources of the reports in the inbox, by folder.
    ///
    /// A report's folder appears in the inbox with its source.json, which never changes after, so
    /// the dashboard refreshing every two seconds reads only the reports that are new since it last
    /// looked.
    private nonisolated static let knownSources = Mutex<[URL: ReportSource]>([:])

    /// The newest reports in the inbox, with where each went, and when each device last sent one
    /// and whether that one came over Tailscale, from every report in the inbox rather than only
    /// those shown.
    ///
    /// Only the newest `limit` are read beyond their source.json, and each source.json only once.
    nonisolated static func readReports(paths: HubPaths, limit: Int = 30) -> (
        rows: [ReportRow], lastReport: [String: Date], lastReportOverTailscale: Set<String>
    ) {
        let files = FileManager.default
        let known = knownSources.withLock { $0 }
        var all: [(folder: URL, source: ReportSource)] = []
        for app in (try? files.contentsOfDirectory(atPath: paths.inbox.path)) ?? [] where !app.hasPrefix(".") {
            let appFolder = paths.inbox.appending(path: app, directoryHint: .isDirectory)
            for name in (try? files.contentsOfDirectory(atPath: appFolder.path)) ?? [] where !name.hasPrefix(".") {
                let folder = appFolder.appending(path: name, directoryHint: .isDirectory)
                if let source = known[folder] {
                    all.append((folder, source))
                    continue
                }
                // A folder without its source.json isn't a filed report.
                guard let data = try? Data(contentsOf: folder.appending(path: Inbox.sourceFile)),
                    let source = try? HubPaths.decoder.decode(ReportSource.self, from: data)
                else { continue }
                all.append((folder, source))
            }
        }
        knownSources.withLock { $0 = Dictionary(all, uniquingKeysWith: { first, _ in first }) }
        let lastSource = Dictionary(all.map { ($0.source.device, $0.source) }) { first, second in
            first.receivedAt >= second.receivedAt ? first : second
        }
        let lastReport = lastSource.mapValues(\.receivedAt)
        let overTailscale = Set(lastSource.filter { $0.value.viaTailscale == true }.keys)
        // Reports received in the same second keep their order: dates keep their milliseconds, and
        // the folder breaks a tie, its name read once for each rather than at every comparison.
        let newest = all.map { (folder: $0.folder, source: $0.source, name: $0.folder.lastPathComponent) }.sorted {
            ($0.source.receivedAt, $0.name) > ($1.source.receivedAt, $1.name)
        }.prefix(limit)
        let database = CodexThreads.newestDatabase()
        let rows = newest.map { report in
            let folder = report.folder
            let listing = ReportListing.load(from: folder)
            let (agent, chat, isWaiting) = destination(of: folder, codexDatabase: database)
            return ReportRow(
                id: folder.path,
                folder: folder,
                device: report.source.deviceName,
                receivedAt: report.source.receivedAt,
                viaTailscale: report.source.viaTailscale == true,
                agent: agent,
                chat: chat,
                isWaiting: isWaiting,
                thumbnail: ReportContent.snapshots(in: folder, listing: listing).first,
                notes: notes(of: listing)
            )
        }
        return (Array(rows), lastReport, overTailscale)
    }

    /// The agent and chat a report went to: what the hub saved when it delivered it, or the
    /// chat that took it through MCP or a hook.
    ///
    /// A report the hub left waiting, or set to go with a chat's next message, shows as waiting
    /// until a chat takes it, and then shows that chat. No dates are compared: a wait is saved only
    /// while no other chat holds the report, so a claim next to one always came after it. A claim
    /// whose hand-over was interrupted doesn't count: the report is free again, as
    /// `Inbox.unclaimedReports` has it.
    nonisolated static func destination(of folder: URL, codexDatabase: URL?) -> (
        agent: String, chat: String, isWaiting: Bool
    ) {
        destination(
            delivery: ChatDelivery.load(from: folder),
            claim: Inbox.activeClaim(of: folder),
            codexDatabase: codexDatabase
        )
    }

    /// `destination(of:codexDatabase:)` from a delivery and claim already read, so the report
    /// viewer can derive this and the chat to open from the same reads.
    nonisolated static func destination(delivery: ChatDelivery?, claim: Claim?, codexDatabase: URL?) -> (
        agent: String, chat: String, isWaiting: Bool
    ) {
        if let delivery, !(delivery.isPending && claim != nil) {
            let agent = delivery.agent.flatMap(Agent.init(rawValue:))?.name ?? "Not sent"
            // A report set to go with a chat's next message isn't in that chat yet.
            let chat = delivery.kind == .nextMessage ? "\(delivery.title) (next message)" : delivery.title
            return (agent, chat, delivery.isPending)
        }
        if let claim {
            let agent = Agent(rawValue: claim.agent)?.name ?? claim.agent
            return (agent, chatTitle(claim, codexDatabase: codexDatabase), false)
        }
        return ("Not sent", "Waiting in the inbox", true)
    }

    /// A chat's title for a report taken before the hub saved where reports went: the Codex
    /// chat's title, "New chat in …" for one the hub started, else the chat's folder.
    nonisolated static func chatTitle(_ claim: Claim, codexDatabase: URL?) -> String {
        let folder = claim.folder.isEmpty ? nil : URL(filePath: claim.folder).lastPathComponent
        if let thread = ChatID.agentID(of: claim.chat, agent: .codex) {
            return CodexThreads.title(of: thread, in: codexDatabase) ?? folder ?? "Codex chat"
        }
        if ChatID.isStarted(claim.chat) { return "New chat" + (folder.map { " in \($0)" } ?? "") }
        return folder ?? "Chat"
    }

    /// The report's notes in their numbers' order, each as "Log milestone: This is ugly".
    ///
    /// None when an item lacks its number, title or note.
    nonisolated static func notes(in folder: URL) -> [Note] {
        notes(of: ReportListing.load(from: folder))
    }

    nonisolated static func notes(of listing: ReportListing?) -> [Note] {
        guard
            let items = listing?.items?.map({ item in
                item.number.flatMap { number in
                    item.title.flatMap { title in item.note.map { (number, title, $0, item.element) } }
                }
            }).allPresent()
        else { return [] }
        return items.sorted { $0.0 < $1.0 }.map { number, title, note, element in
            let name = element?.label ?? element?.identifier ?? title
            return Note(number: number, text: "\(name): \(note.isEmpty ? "No note" : note)")
        }
    }

    /// Simulators that are booted, from `simctl`.
    ///
    /// None when `simctl` fails or takes longer than 10 seconds, so a stalled CoreSimulator can't
    /// hold up every later refresh of the dashboard.
    nonisolated static func fetchBootedSimulators() -> [(udid: String, name: String)] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "list", "devices", "booted", "-j"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        // Without Xcode's simctl there are no simulators to show.
        guard (try? process.run()) != nil else { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        struct List: Decodable {
            struct Device: Decodable {
                var udid: String
                var name: String
            }
            var devices: [String: [Device]]
        }
        guard let list = try? HubPaths.decoder.decode(List.self, from: data) else { return [] }
        return list.devices.values.flatMap { $0 }.map { ($0.udid, $0.name) }
    }
}
#endif
