#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import RedlineTool

/// SwiftUI ignores clicks outside the scroll view when the test process has no key window.
private final class TestReviewWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// Render the Cleanup page with a dedicated test home and generated files only.
@Test @MainActor func renderSessionFiles() async throws {
    guard let path = ProcessInfo.processInfo.environment["REDLINE_FILE_PROOF"] else { return }
    let output = URL(filePath: path, directoryHint: .isDirectory)
    try #require(output.lastPathComponent.hasPrefix("redline-proof-"))
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let temp = TemporaryFolder("SessionFilesProof")
    let paths = HubPaths(root: temp.url)
    let store = RunStore(paths)
    let link = SessionLink(executable: "/usr/bin/true")
    let active = AgentSession(link: link.id, agent: "codex", key: UUID().uuidString, project: "Recipes")
    let done = AgentSession(link: UUID(), agent: "claude", key: UUID().uuidString, project: "Weather", ended: true)
    try store.changeSessions { sessions, _ in
        sessions.sessions = [active, done]
        sessions.links["codex"] = link
    }
    for session in [active, done] {
        let folder = store.sessionFolder(session).appending(path: "Screens/Light")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 1...(session.ended ? 2 : 12) {
            let file = folder.appending(component: "Recipe-\(index).png")
            try Data(repeating: 17, count: index * 128_000).write(to: file)
        }
    }
    _ = NSApplication.shared
    let hub = Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
    let desktop = DesktopApp(hub: hub, background: true)
    let model = desktop.model
    model.checkedWelcome = true
    model.page = .cleanup
    await model.refresh()
    defer { desktop.window?.close() }
    desktop.showDashboard()
    let window = try #require(desktop.window)
    window.appearance = NSAppearance(named: .aqua)
    window.setContentSize(NSSize(width: 1200, height: 820))
    func capture(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .seconds(1))
        let host = try #require(window.contentView?.superview)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: output.appending(component: name + ".png"))
    }
    try await Task.sleep(for: .milliseconds(500))
    model.dashboardVisible = true
    try await Task.sleep(for: .seconds(1))
    try await capture(window, "Cleanup")
    func click(_ target: NSWindow, _ x: CGFloat, _ fromTop: CGFloat) async throws {
        target.makeKey()
        let point = NSPoint(x: x, y: target.frame.height - fromTop)
        for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: kind,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: target.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )
            )
            target.sendEvent(event)
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(600))
    }
    let summary = try #require(store.filesBySession(home: temp.url, only: active.id, summariesOnly: true).first)
    let sheet = TestReviewWindow(
        contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    sheet.contentView = NSHostingView(rootView: SessionFileSheet(model: model, summary: summary))
    sheet.appearance = NSAppearance(named: .aqua)
    sheet.isReleasedWhenClosed = false
    sheet.center()
    sheet.makeKeyAndOrderFront(nil)
    defer { sheet.close() }
    try await Task.sleep(for: .seconds(1))
    try await click(sheet, 80, 92)
    try await capture(sheet, "SelectAll")
    try await click(sheet, 760, 538)
    try await capture(sheet, "ConfirmAll")
    try await click(sheet, 760, 540)
    #expect(try store.filesBySession(home: temp.url, only: active.id).first?.fileCount == 12)
    try await click(sheet, 195, 92)
    try await capture(sheet, "DeselectAll")
    let selectAll = try #require(
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        )
    )
    let handledShortcut = sheet.performKeyEquivalent(with: selectAll)
    #expect(handledShortcut)
    try await capture(sheet, "Shortcut")
    try await click(sheet, 195, 92)
    try await click(sheet, 44, 146)
    try await capture(sheet, "Review")
    try await click(sheet, 760, 538)
    try await capture(sheet, "Confirm")
    let selected = store.sessionFolder(active).appending(path: "Screens/Light/Recipe-12.png")
    #expect(fm.fileExists(atPath: selected.path))
    try await click(sheet, 760, 540)
    #expect(try store.filesBySession(home: temp.url, only: active.id).first?.fileCount == 12)
    try await click(sheet, 760, 538)
    try await click(sheet, 90, 540)
    try await capture(sheet, "After")
    #expect(!fm.fileExists(atPath: selected.path))
    let sessions = try store.filesBySession(home: temp.url)
    #expect(sessions.first { $0.id == active.id && $0.active }?.fileCount == 11)
    #expect(sessions.first { $0.id == done.id }?.fileCount == 2)
}
#endif
