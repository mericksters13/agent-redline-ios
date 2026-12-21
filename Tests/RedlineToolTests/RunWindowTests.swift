#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import RedlineTool

/// Opt in with a disposable demo home only.
///
/// The screenshot contains the agent's task and simulator screen.
struct RunWindowTests {
    @Test @MainActor func hiddenDashboardLoadsSetupWithoutPolling() async {
        let folder = TemporaryFolder("DashboardVisibility")
        let model = RunModel(store: RunStore(HubPaths(root: folder.url)))
        model.dashboardVisible = false
        await model.startDashboard()
        #expect(model.checkedWelcome && model.showingSetup)
        await model.observe()
        #expect(model.free == nil)
    }

    @Test @MainActor func selectionTracksTheRunInsteadOfItsRow() {
        let folder = TemporaryFolder("DashboardSelection")
        let model = RunModel(store: RunStore(HubPaths(root: folder.url)))
        let request = RunRequest(
            key: "first",
            session: "session",
            agent: "Local test",
            task: "Check both screens",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-27-0"),
            companion: SimulatorProfile(type: "Apple-Watch-Series-11-46mm", runtime: "watchOS-27-0")
        )
        let held = SimulatorRun(request: request, phase: .isolated)
        let current = SimulatorRun(request: request, phase: .running, device: UUID(), companionDevice: UUID())
        model.ledger.runs = [held, current]
        #expect(model.selected?.id == current.id)
        #expect(model.ledger.simulatorCount == 2)
        #expect(request.deviceNames == "iPhone 17 Pro + Apple Watch Series 11 46mm")
        #expect(request.companion?.systemName == "watchOS 27.0")
        model.page = .simulators
        model.show(held)
        #expect(model.page == .runs)
        model.ledger.runs.reverse()
        #expect(model.selected?.id == held.id)
        model.ledger.runs.removeAll { $0.id == held.id }
        #expect(model.selected?.id == current.id)
        model.ledger.runs = []
        #expect(model.selected == nil)
    }

    @Test @MainActor func runHighlightsFollowPhaseChangesAcrossSections() {
        let request = RunRequest(
            key: "phone",
            session: "demo",
            agent: "Local test",
            task: "Check the counter",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-27-0")
        )
        let queued = SimulatorRun(request: request)
        let previous = SimulatorRun(request: request, phase: .finished)
        let before = RunLedger(runs: [previous, queued])
        var after = RunLedger(runs: [queued, previous, SimulatorRun(request: request)])
        after.runs[1].keepBuild = true
        let page = RunModel.Page.runs
        #expect(page.changedStatuses(from: before, to: after).isEmpty)
        after.runs[0].phase = .building
        #expect(page.changedStatuses(from: before, to: after) == [queued.id])
        #expect(RunModel.Page.reports.changedStatuses(from: before, to: after).isEmpty)
        let active = after
        after.runs[0].phase = .finished
        #expect(page.changedStatuses(from: active, to: after) == [queued.id])
    }

    @Test @MainActor func simulatorHighlightsFollowBothDevicesUntilRelease() {
        let phone = SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-27-0")
        let watch = SimulatorProfile(type: "Apple-Watch-Series-11-46mm", runtime: "watchOS-27-0")
        let devices = [phone, watch, phone].map { ManagedSimulator(id: UUID(), name: $0.modelName, profile: $0) }
        let request = RunRequest(
            key: "pair",
            session: "demo",
            agent: "Local test",
            task: "Check both screens",
            project: "PairDemo.xcodeproj",
            scheme: "PairDemo",
            profile: phone,
            companion: watch
        )
        let pair = Set([devices[0].id, devices[1].id])
        let run = SimulatorRun(
            request: request,
            phase: .building,
            device: devices[0].id,
            companionDevice: devices[1].id
        )
        let pool = RunLedger(devices: devices)
        var active = RunLedger(devices: devices, runs: [run])
        let page = RunModel.Page.simulators
        #expect(page.changedStatuses(from: RunLedger(), to: active).isEmpty)
        #expect(page.changedStatuses(from: pool, to: active) == pair)
        let building = active
        active.runs[0].phase = .resetting
        #expect(page.changedStatuses(from: building, to: active) == pair)
        #expect(page.changedStatuses(from: active, to: active).isEmpty)
        let resetting = active
        active.runs[0].phase = .finished
        #expect(page.changedStatuses(from: resetting, to: active) == pair)
    }

    @Test @MainActor func onlySuccessfulSettingsWritesConfirmTheSave() async throws {
        let folder = TemporaryFolder("DashboardSave")
        let store = RunStore(HubPaths(root: folder.url))
        let model = RunModel(store: store)
        var confirmations = 0
        var limits = model.ledger.limits
        limits.parallel = 3
        model.update(limits) { confirmations += 1 }
        model.update(limits) { confirmations += 1 }
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(confirmations == 1)
        #expect(try store.read().limits == limits)

        try store.change { $0.limits.parallel = 1 }
        limits.parallel = 4
        model.update(limits) { confirmations += 1 }
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(confirmations == 1)
        #expect(model.error != nil)
        #expect(try store.read().limits.parallel == 1)

        model.update(limits) { confirmations += 1 }
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(confirmations == 2)
        #expect(model.error == nil)
        #expect(try store.read().limits == limits)
    }

    @Test @MainActor func diskWarningMatchesTheCleanupTarget() {
        let folder = TemporaryFolder("DashboardDisk")
        let model = RunModel(store: RunStore(HubPaths(root: folder.url)))
        model.ledger.limits.minimumGB = 25
        #expect(!model.belowMinimum)
        model.free = 25
        #expect(!model.belowMinimum)
        model.free = 24
        #expect(model.belowMinimum)
        model.ledger.limits.minimumGB = 20
        #expect(!model.belowMinimum)
    }

    @Test @MainActor func dashboardRetainsAccessToReportsAndConnections() {
        let folder = TemporaryFolder("Desktop")
        let paths = HubPaths(root: folder.url)
        let hub = Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
        let app = DesktopApp(hub: hub, background: true)
        #expect(app.window == nil)
        #expect(app.model.page == .runs)
        #expect(RunModel.Page.allCases == [.runs, .simulators, .reports, .connections, .workflow, .limits, .cleanup])
        #expect(app.model.store.root == paths.root.appending(path: "runs", directoryHint: .isDirectory))
    }

    @Test @MainActor func renderDemoRuns() async throws {
        guard let root = ProcessInfo.processInfo.environment["REDLINE_DEMO_PROOF"] else { return }
        _ = NSApplication.shared
        let output = URL(filePath: root, directoryHint: .isDirectory)
        let paths = HubPaths(root: output.appending(path: "home/Library/Application Support/Redline"))
        let hub = Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
        let desktop = DesktopApp(hub: hub, background: true)
        let model = desktop.model
        await model.refresh()
        let runs = model.ledger.runs
        let demo = try #require(
            runs.last { $0.bundle == "com.agentredline.demo" || $0.bundle == "com.agentredline.pairdemo" }
                ?? runs.last { $0.request.scheme == "PairDemo" && $0.request.project.hasSuffix("/PairDemo.xcodeproj") }
        )
        model.show(demo)
        defer { desktop.window?.close() }
        #expect(desktop.window == nil)
        desktop.showDashboard()
        let window = try #require(desktop.window)
        #expect(window.isVisible)
        #expect(window.styleMask.contains(.resizable))
        desktop.showDashboard()
        #expect(desktop.window === window)
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 1280, height: 800))
        let host = try #require(window.contentView?.superview)
        for page in RunModel.Page.allCases {
            // Load the cleanup list even when another window covers the capture.
            model.dashboardVisible = true
            if page == .cleanup { window.setContentSize(NSSize(width: 1280, height: 1100)) }
            model.page = page
            try await Task.sleep(for: .seconds(page == .runs && demo.phase == .running ? 10 : 1))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: output.appending(component: page.rawValue + ".png"))
        }
        window.performClose(nil)
        #expect(desktop.window == nil)
        #expect(!desktop.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        _ = desktop.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        #expect(desktop.window?.isVisible == true)
        #expect(model.page == .cleanup)
    }
}
#endif
