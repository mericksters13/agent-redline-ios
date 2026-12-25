#if os(macOS)
import AppKit
import SwiftUI

@MainActor
@Observable
final class RunModel {
    enum Page: String, CaseIterable, Identifiable {
        case runs = "Runs"
        case simulators = "Simulators"
        case reports = "Reports"
        case connections = "Connections"
        case workflow = "Agent workflow"
        case limits = "Limits"
        case cleanup = "Cleanup"
        var id: String { rawValue }
        func changedStatuses(from old: RunLedger, to new: RunLedger) -> Set<UUID> {
            switch self {
            case .runs:
                var previous: [UUID: SimulatorRun.Phase] = [:]
                for run in old.runs { previous[run.id] = run.phase }
                return Set(
                    new.runs.compactMap { run in
                        guard let phase = previous[run.id], phase != run.phase else { return nil }
                        return run.id
                    }
                )
            case .simulators:
                let known = Set(old.devices.map(\.id))
                return Set(
                    new.devices.compactMap { device in
                        guard known.contains(device.id),
                            old.occupant(device.id)?.phase != new.occupant(device.id)?.phase
                        else { return nil }
                        return device.id
                    }
                )
            default: return []
            }
        }

        @MainActor var icon: Image {
            switch self {
            case .runs: RunIcon.layers
            case .simulators: RunIcon.phone
            case .reports: RunIcon.inbox
            case .connections: Image(systemName: "cable.connector.horizontal")
            case .workflow: RunIcon.terminal
            case .limits: RunIcon.sliders
            case .cleanup: RunIcon.disk
            }
        }
        @MainActor var titleIcon: Image {
            switch self {
            case .runs: RunIcon.layersTitle
            case .simulators: RunIcon.phoneTitle
            case .reports: RunIcon.inbox
            case .connections: Image(systemName: "cable.connector.horizontal")
            case .workflow: RunIcon.terminalTitle
            case .limits: RunIcon.limitsTitle
            case .cleanup: RunIcon.diskTitle
            }
        }
    }

    let store: RunStore
    var ledger = RunLedger()
    var simlessCounts: (builds: Int, hosts: Int)?
    var sessionLog = SessionLog()
    var hookIssues: [Agent: ConnectionHealth] = [:]
    var codexIssue: ConnectionHealth? = .checking
    var checkingTrust = false
    private(set) var connectionReadFailed = false

    var linkedAgents: [Agent] {
        Agent.allCases.filter { sessionLog.links[$0.rawValue] != nil }
    }

    var permissionsReady: Bool {
        !connectionReadFailed && !linkedAgents.isEmpty && linkedAgents.allSatisfy { health($0).permitsSetup }
    }
    private var checkedLink: UUID?
    private var checkedConfig: [Date?]?

    func health(_ agent: Agent) -> ConnectionHealth {
        guard !connectionReadFailed else { return .unreadable }
        guard let link = sessionLog.links[agent.rawValue] else { return .disconnected }
        if let issue = hookIssues[agent] { return issue }
        if agent == .codex {
            if checkingTrust || checkedLink != link.id { return .checking }
            if let codexIssue { return codexIssue }
        }
        return .activity(link)
    }

    func checkConnections() async {
        checkedLink = nil
        await refresh(afterCleanup: true)
    }

    private func checkTrust(_ date: [Date?]) async {
        guard let link = sessionLog.links[Agent.codex.rawValue], hookIssues[.codex] == nil else {
            checkedLink = nil
            return
        }
        guard !checkingTrust, checkedLink != link.id || checkedConfig != date else { return }
        checkingTrust = true
        defer { checkingTrust = false }
        let issue = await Self.trust(link)
        guard !Task.isCancelled, sessionLog.links[Agent.codex.rawValue]?.id == link.id else { return }
        checkedLink = link.id
        checkedConfig = date
        codexIssue = issue
    }

    @concurrent private static func trust(_ link: SessionLink) async -> ConnectionHealth? {
        CodexHookCheck.check(link)
    }
    var sessionExecutable = Bundle.main.executablePath ?? CommandLine.arguments[0]

    func track(_ agent: Agent, enabled: Bool, claudeFolder: String? = nil) {
        let command = enabled ? sessionExecutable : nil
        if agent == .codex { checkedLink = nil }
        error = nil
        perform { store in
            try store.setTracking(
                agent,
                executable: command,
                file: AgentSettings.fileURL(for: agent),
                claudeFolder: claudeFolder
            )
        }
    }
    func setRouting(_ enabled: Bool) {
        error = nil
        perform { store in
            try store.change { $0.limits.routeTemporary = enabled }
        }
    }

    var page = Page.runs
    var dashboardVisible = true
    var checkedWelcome = false
    var showingSetup = false
    var setupIntent = SetupIntent()
    var demoRoot = Bundle.main.resourceURL?.appending(component: "Demo")

    func beginSetup(_ goal: SetupIntent.Goal) {
        setupIntent = SetupIntent(goal: goal, project: setupIntent.project, scheme: setupIntent.scheme)
        error = nil
        showingSetup = true
    }

    func startDashboard() async {
        if !checkedWelcome {
            do {
                let (state, welcome) = try await Self.firstVisit(store)
                guard !Task.isCancelled else { return }
                ledger = state
                setupIntent = state.setupIntent ?? SetupIntent()
                showingSetup = welcome && page == .runs
            } catch { self.error = error.localizedDescription }
            checkedWelcome = true
        }
    }

    @concurrent private static func firstVisit(_ store: RunStore) async throws -> (RunLedger, Bool) {
        let hint = try store.takeSetupHint()
        let ledger = try store.read()
        return (ledger, hint != nil || store.needsWelcome(ledger))
    }

    var selection: UUID?
    var profiles: [SimulatorProfile] = []
    var checkingCatalog = false
    var profile: SimulatorProfile?
    private var previousTicks = RunStore.ticks()
    var cpu: Int?
    var free: Int?
    var busy = false
    var error: String?
    var memoryWarning = false
    var selected: SimulatorRun? {
        if let selection, let selected = ledger.runs.first(where: { $0.id == selection }) { return selected }
        return ledger.runs.first { $0.phase.holdsDevice && $0.phase != .isolated }
            ?? ledger.runs.first { $0.phase == .isolated }
            ?? ledger.runs.first { $0.phase == .queued }
            ?? ledger.runs.last
    }

    var belowMinimum: Bool { ledger.limits.belowMinimum(free) }

    func openSimulator() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iphonesimulator") else {
            error = "Open Simulator from the Xcode developer tools."
            return
        }
        Task {
            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func show(_ run: SimulatorRun) {
        selection = run.id
        page = .runs
    }

    init(store: RunStore) { self.store = store }

    func observe() async {
        while dashboardVisible && !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func refresh(afterCleanup: Bool = false) async {
        do {
            let includeSessions = afterCleanup || showingSetup || page == .connections || page == .cleanup
            let snapshot = try await Self.load(store, includeSessions: includeSessions)
            if ledger != snapshot.0 { ledger = snapshot.0 }
            if let previousTicks { cpu = RunStore.cpuPercent(since: previousTicks) }
            previousTicks = RunStore.ticks()
            simlessCounts = snapshot.6
            free = snapshot.1
            memoryWarning = snapshot.2
            if let sessions = snapshot.3 {
                connectionReadFailed = false
                if sessionLog != sessions { sessionLog = sessions }
                if hookIssues != snapshot.4 { hookIssues = snapshot.4 }
                if dashboardVisible && (showingSetup || page == .connections) {
                    await checkTrust(snapshot.5)
                }
            }
        } catch {
            simlessCounts = nil
            connectionReadFailed = true
            checkedLink = nil
            self.error = error.localizedDescription
        }
    }

    @concurrent private static func load(_ store: RunStore, includeSessions: Bool) async throws -> (
        RunLedger, Int?, Bool, SessionLog?, [Agent: ConnectionHealth], [Date?], (builds: Int, hosts: Int)?
    ) {
        let used = try? store.simlessCounts()
        if !includeSessions { return (try store.read(), store.freeGB(), store.memoryWarning, nil, [:], [], used) }
        let sessions = try store.sessions()
        var issues: [Agent: ConnectionHealth] = [:]
        for agent in Agent.allCases {
            guard let link = sessions.links[agent.rawValue] else { continue }
            issues[agent] = ConnectionHealth.installation(link, agent: agent, file: link.settingsFile(for: agent))
        }
        let config = AgentSettings.homeDirectory().appending(path: ".codex/config.toml")
        let date = [config, AgentSettings.fileURL(for: .codex)].map {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return (try store.read(), store.freeGB(), store.memoryWarning, sessions, issues, date, used)
    }

    func catalog() async {
        guard !checkingCatalog else { return }
        checkingCatalog = true
        defer { checkingCatalog = false }
        do {
            profiles = try await Self.installed(store)
            if !profiles.contains(where: { $0 == profile }) {
                profile = SimulatorProfile.preferred(in: profiles, managed: ledger.devices)
            }
        } catch {
            profiles = []
            profile = nil
            self.error = error.localizedDescription
        }
    }

    @concurrent private static func installed(_ store: RunStore) async throws -> [SimulatorProfile] {
        try RunXcode(store: store).inventory().profiles.sorted {
            $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }

    func perform(
        refreshSessions: Bool = false,
        onSuccess: @escaping @MainActor () -> Void = {},
        _ action: @escaping @Sendable (RunStore) throws -> Void
    ) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Self.apply(action, store: store)
                onSuccess()
            } catch { self.error = error.localizedDescription }
            await refresh(afterCleanup: refreshSessions)
        }
    }

    @concurrent private static func apply(_ action: @Sendable (RunStore) throws -> Void, store: RunStore) async throws {
        try action(store)
    }

    private(set) var lastCleanupCount: Int?

    func cleanUpNow() {
        guard !busy else { return }
        busy = true
        lastCleanupCount = nil
        error = nil
        Task {
            defer { busy = false }
            do {
                lastCleanupCount = try await Self.cleanSessionFiles(store)
            } catch { self.error = error.localizedDescription }
            await refresh(afterCleanup: true)
        }
    }

    @concurrent private static func cleanSessionFiles(_ store: RunStore) async throws -> Int {
        try store.cleanSessionFiles(manual: true)
    }

    func update(_ limits: RunLimits, onSaved: @escaping @MainActor () -> Void = {}) {
        guard !busy else { return }
        lastCleanupCount = nil
        error = nil
        let previous = ledger.limits
        perform(refreshSessions: true, onSuccess: onSaved) { store in
            try store.change { ledger in
                guard ledger.limits == previous else { throw RunProblem("The settings changed. Try again.") }
                ledger.limits = limits
                ledger.setupLimitsReviewed = true
            }
            if previous.simlessBuilds != limits.simlessBuilds || previous.simlessHosts != limits.simlessHosts {
                store.maintainSimless()
            }
            try store.relieveDisk()
        }
    }

    func openInbox() {
        let inbox = store.root.deletingLastPathComponent().appending(path: "inbox")
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            NSWorkspace.shared.open(inbox)
        } catch { self.error = error.localizedDescription }
    }
}
#endif
