#if os(macOS)
import AppKit
import SwiftUI

@MainActor
enum RunWindow {
    private static var window: NSWindow?
    private static var observer: (any NSObjectProtocol)?

    static func show() {
        defer { NSApp.activate() }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSHostingController(rootView: RunDashboard(model: RunModel(store: RunStore(.standard))))
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Redline"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.isReleasedWhenClosed = false
        window.center()
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                Self.window = nil
            }
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}

@MainActor
@Observable
final class RunModel {
    enum Page: String, CaseIterable, Identifiable {
        case runs = "Runs"
        case simulators = "Simulators"
        case workflow = "Agent workflow"
        case limits = "Limits"
        case cleanup = "Cleanup"
        var id: String { rawValue }
        @MainActor var icon: Image {
            switch self {
            case .runs: RunIcon.layers
            case .simulators: RunIcon.phone
            case .workflow: RunIcon.terminal
            case .limits: RunIcon.sliders
            case .cleanup: RunIcon.disk
            }
        }
        @MainActor var titleIcon: Image {
            switch self {
            case .runs: RunIcon.layersTitle
            case .simulators: RunIcon.phoneTitle
            case .workflow: RunIcon.terminalTitle
            case .limits: RunIcon.limitsTitle
            case .cleanup: RunIcon.diskTitle
            }
        }
    }

    let store: RunStore
    var ledger = RunLedger()
    var page = Page.runs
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

    var belowMinimum: Bool { free.map { $0 < ledger.limits.minimumGB } ?? false }

    func show(_ run: SimulatorRun) {
        selection = run.id
        page = .runs
    }

    init(store: RunStore) { self.store = store }

    func observe() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func refresh() async {
        do {
            let snapshot = try await Self.load(store)
            if ledger != snapshot.0 { ledger = snapshot.0 }
            if let previousTicks { cpu = RunStore.cpuPercent(since: previousTicks) }
            previousTicks = RunStore.ticks()
            free = snapshot.1
            memoryWarning = snapshot.2
        } catch { self.error = error.localizedDescription }
    }

    @concurrent private static func load(_ store: RunStore) async throws -> (RunLedger, Int?, Bool) {
        (try store.read(), store.freeGB(), store.memoryWarning)
    }

    func catalog() async {
        guard !checkingCatalog else { return }
        checkingCatalog = true
        defer { checkingCatalog = false }
        do {
            profiles = try await Self.installed(store)
            if !profiles.contains(where: { $0 == profile }) { profile = profiles.first }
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

    func perform(_ action: @escaping @Sendable (RunStore) throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await Self.apply(action, store: store) } catch { self.error = error.localizedDescription }
            await refresh()
        }
    }

    @concurrent private static func apply(_ action: @Sendable (RunStore) throws -> Void, store: RunStore) async throws {
        try action(store)
    }

    func update(_ limits: RunLimits) {
        let previous = ledger.limits
        perform { store in
            try store.change { ledger in
                guard ledger.limits == previous else { throw RunProblem("The settings changed. Try again.") }
                ledger.limits = limits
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
