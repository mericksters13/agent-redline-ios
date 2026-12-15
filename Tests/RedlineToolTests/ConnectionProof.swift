#if os(macOS)
import AppKit
import Testing
@testable import RedlineTool

/// Runs only in the disposable home prepared by the local agent integration test.
@Test @MainActor func recordAgentConnections() async throws {
    guard let path = ProcessInfo.processInfo.environment["REDLINE_TRACKING_PROOF"] else { return }
    let output = URL(filePath: path, directoryHint: .isDirectory)
    let home = output.appending(path: "home", directoryHint: .isDirectory)
    let projects = try #require(ProcessInfo.processInfo.environment["REDLINE_PROOF_PROJECTS"])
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
    window.setContentSize(NSSize(width: 1180, height: 920))
    let host = try #require(window.contentView?.superview)
    // Record independent file checks at the same time as the app window.
    struct Receipt: Decodable {
        var files: [String]
        var sizes: [Int]
    }

    func check(_ name: String) throws -> [String] {
        let project = URL(filePath: projects).appending(component: name)
        let result = project.appending(component: "result.json")
        guard fm.fileExists(atPath: result.path) else { return ["Waiting", "Waiting", "Waiting"] }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: result))
        guard receipt.files.count == 2, receipt.sizes.count == 2,
            fm.fileExists(atPath: project.appending(component: "smoke.py").path)
        else { throw RunProblem("The project files or test receipt are incomplete.") }
        var states = [String]()
        for (i, file) in receipt.files.enumerated() {
            let url = URL(filePath: file)
            guard url.deletingLastPathComponent().lastPathComponent.hasPrefix("redline-") else {
                throw RunProblem("The test output is outside the private folder.")
            }
            do {
                let attributes = try fm.attributesOfItem(atPath: file)
                guard let size = attributes[.size] as? NSNumber, size.intValue == receipt.sizes[i] else {
                    throw RunProblem("The test output size changed.")
                }
                states.append("\(size.intValue / 1024) KiB")
            } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
                states.append("Absent")
            }
        }
        return states + ["Both present"]
    }

    var n = 0
    func frames(_ count: Int) async throws {
        for _ in 0..<count {
            try await Task.sleep(for: .milliseconds(160))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw RunProblem("Cannot capture the Redline window.")
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
                throw RunProblem("Cannot encode the captured frame.")
            }
            try data.write(to: output.appending(path: String(format: "frames/%05d.jpg", n)))
            let readings = try check("CodexDemo") + check("ClaudeDemo")
            try JSONEncoder().encode(readings).write(to: output.appending(path: String(format: "frames/%05d.json", n)))
            n += 1
        }
        while model.busy { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.error == nil)
    }
    func signal(_ name: String) throws {
        try Data(String(n).utf8).write(to: output.appending(component: name))
    }
    try await frames(10)
    model.track(.codex, enabled: true)
    try await frames(10)
    model.track(.claude, enabled: true)
    try await frames(12)
    try #require(model.sessionLog.links.count == 2 && model.missingHooks.isEmpty)
    model.page = .cleanup
    try await frames(8)
    var limits = model.ledger.limits
    limits.minimumGB = 20
    limits.cleanScratch = true
    limits.routeTemporary = true
    model.update(limits)
    try await frames(10)
    let initialFree = try #require(model.free)
    try #require(initialFree > limits.minimumGB)
    try signal("ready")
    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(160)
        while !condition(), ContinuousClock.now < deadline {
            await model.refresh()
            try await frames(3)
        }
        try #require(condition())
    }
    try await waitUntil {
        let rows = model.sessionLog.sessions
        return rows.count == 2 && rows.allSatisfy { $0.temporaryCount == 2 && !$0.interrupted }
            && rows.first(where: { $0.agent == "codex" })?.ended == true
    }
    try signal("codex-ended")
    try await frames(14)
    try #require(try check("CodexDemo")[0] != "Absent")
    try #require(try check("ClaudeDemo")[0] != "Absent")
    try signal("manual")
    model.cleanUpNow()
    try await frames(12)
    try #require(try check("CodexDemo") == ["Absent", "Absent", "Both present"])
    try #require(try check("ClaudeDemo")[0] != "Absent")
    try signal("manual-done")
    try await waitUntil { model.sessionLog.sessions.allSatisfy { $0.ended } }
    try signal("both-ended")
    try await frames(14)
    try #require(try check("ClaudeDemo")[0] != "Absent")
    model.page = .limits
    try await frames(10)
    let free = try #require(model.free)
    try #require(free > limits.minimumGB && free < 990)
    limits.minimumGB = free + 10
    try signal("raise-limit")
    model.update(limits)
    try await frames(12)
    model.page = .cleanup
    try signal("automatic")
    try await frames(22)
    try #require(model.sessionLog.sessions.allSatisfy { $0.removed == 2 && $0.temporaryCount == 0 })
    try #require(try check("ClaudeDemo") == ["Absent", "Absent", "Both present"])
    model.page = .connections
    try signal("disconnect")
    try await frames(8)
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
