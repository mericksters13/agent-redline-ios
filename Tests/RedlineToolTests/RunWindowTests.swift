#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import RedlineTool

/// Opt in with a disposable demo home only.
///
/// The screenshot contains the agent's task and simulator screen.
struct RunWindowTests {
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
        model.selection = demo.id
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 790),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: RunDashboard(model: model))
        window.contentView = host
        window.setContentSize(NSSize(width: 1280, height: 790))
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderFront(nil)
        defer { window.close() }
        for page in [RunModel.Page.runs, .cleanup, .limits] {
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
