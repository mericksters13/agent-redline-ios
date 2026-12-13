#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import RedlineTool

/// Opt in with a disposable demo home only.
///
/// The screenshot contains the agent's task and simulator screen.
struct RunWindowTests {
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

    @Test @MainActor func diskWarningMatchesTheAdmissionThreshold() {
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

    @Test @MainActor func renderDemoRuns() async throws {
        guard let root = ProcessInfo.processInfo.environment["REDLINE_DEMO_PROOF"] else { return }
        _ = NSApplication.shared
        let output = URL(filePath: root, directoryHint: .isDirectory)
        let store = RunStore(HubPaths(root: output.appending(path: "home/Library/Application Support/Redline")))
        let model = RunModel(store: store)
        await model.refresh()
        let runs = model.ledger.runs
        let demo = try #require(
            runs.last { $0.bundle == "com.agentredline.demo" || $0.bundle == "com.agentredline.pairdemo" }
                ?? runs.last { $0.request.scheme == "PairDemo" && $0.request.project.hasSuffix("/PairDemo.xcodeproj") }
        )
        model.show(demo)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: RunDashboard(model: model))
        window.contentView = host
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderFront(nil)
        defer { window.close() }
        for page in RunModel.Page.allCases {
            model.page = page
            try await Task.sleep(for: .seconds(page == .runs && demo.phase == .running ? 10 : 1))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: output.appending(component: page.rawValue + ".png"))
        }
    }
}
#endif
