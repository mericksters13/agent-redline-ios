#if os(macOS)
import AppKit
import Testing
@testable import RedlineTool

/// Runs only in the disposable home prepared by the local agent integration test.
@Test @MainActor func recordAgentConnections() async throws {
    guard let path = ProcessInfo.processInfo.environment["REDLINE_TRACKING_PROOF"] else { return }
    let output = URL(filePath: path, directoryHint: .isDirectory)
    let home = output.appending(path: "home", directoryHint: .isDirectory)
    let fm = FileManager.default
    try #require(output.lastPathComponent.hasPrefix("redline-proof-"))
    try #require(fm.fileExists(atPath: output.appending(component: "record-test").path))
    try #require(AgentSettings.homeDirectory().path == home.path)
    try #require(Agent.allCases.allSatisfy { !fm.fileExists(atPath: AgentSettings.fileURL(for: $0).path) })
    _ = NSApplication.shared
    let hub = Hub(paths: .standard, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
    let desktop = DesktopApp(hub: hub, background: true)
    let model = desktop.model
    model.sessionExecutable = home.appending(path: "bin/redline").path
    model.checkedWelcome = true
    model.page = .connections
    await model.refresh()
    defer { desktop.window?.close() }
    desktop.showDashboard()
    let window = try #require(desktop.window)
    window.appearance = NSAppearance(named: .darkAqua)
    window.setContentSize(NSSize(width: 1180, height: 840))
    let host = try #require(window.contentView?.superview)
    var n = 0
    func frames(_ count: Int) async throws {
        for _ in 0..<count {
            try await Task.sleep(for: .milliseconds(160))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]))
            try data.write(to: output.appending(path: String(format: "frames/%05d.jpg", n)))
            n += 1
        }
        while model.busy { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.error == nil)
    }
    func signal(_ name: String) throws {
        try Data(String(n).utf8).write(to: output.appending(component: name))
    }
    try await frames(12)
    model.track(.codex, enabled: true)
    try await frames(12)
    model.track(.claude, enabled: true)
    try await frames(14)
    try #require(model.sessionLog.links.count == 2 && model.missingHooks.isEmpty)
    model.page = .cleanup
    try await frames(8)
    var limits = model.ledger.limits
    limits.cleanScratch = true
    limits.routeTemporary = true
    model.update(limits)
    try await frames(14)
    model.page = .connections
    try signal("ready")
    let deadline = ContinuousClock.now + .seconds(165)
    while !fm.fileExists(atPath: output.appending(component: "done").path), ContinuousClock.now < deadline {
        await model.refresh()
        try await frames(3)
    }
    await model.refresh()
    try signal("results")
    try await frames(15)
    model.page = .cleanup
    try await frames(18)
    model.page = .connections
    try await frames(7)
    for agent in Agent.allCases {
        model.track(agent, enabled: false)
        try await frames(12)
    }
    try #require(model.sessionLog.links.isEmpty)
    try #require(model.sessionLog.sessions.count == 2)
    for row in model.sessionLog.sessions {
        #expect(row.ended && !row.interrupted)
        #expect(row.removed == 2)
        #expect(row.files.isEmpty)
    }
}
#endif
