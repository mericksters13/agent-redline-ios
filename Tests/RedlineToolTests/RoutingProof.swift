#if os(macOS)
import AppKit
import Testing
@testable import RedlineTool

/// Exercise the real dashboard with a disposable pool and two independent Simless hosts.
@Test @MainActor func renderRoutingDashboard() async throws {
    guard let path = ProcessInfo.processInfo.environment["REDLINE_ROUTING_PROOF"] else { return }
    let output = URL(filePath: path, directoryHint: .isDirectory)
    try #require(output.lastPathComponent.hasPrefix("redline-proof-"))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let temp = TemporaryFolder("RoutingProof")
    let paths = HubPaths(root: temp.url)
    let store = RunStore(paths)
    let profile = SimulatorProfile(type: "iPhone-18-Pro", runtime: "iOS-27-0")
    let request = RunRequest(
        key: UUID().uuidString,
        session: "Demo",
        agent: "Redline",
        task: "Check the Welcome screen",
        project: "Demo.xcodeproj",
        scheme: "Demo",
        profile: profile
    )
    // Replay only the approved demo checks. Never open a personal pool from the proof harness.
    let records = output.appending(component: "activities.json")
    let history =
        try FileManager.default.fileExists(atPath: records.path)
        ? HubPaths.decoder.decode([VerificationActivity].self, from: Data(contentsOf: records)) : []
    try store.change { ledger in
        for check in history.sorted(by: { $0.date < $1.date }) { ledger.recordVerification(check) }
        ledger.limits.parallel = 4
        ledger.runs = [SimulatorRun(request: request, phase: .finished, released: .now, removedBuild: true)]
    }
    let slots = store.root.appending(path: "simless-v1", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: slots, withIntermediateDirectories: true)
    func reserve(_ index: Int) throws -> FileHandle {
        let marker = slots.appending(component: "build-\(index).json")
        try JSONEncoder().encode(["key": "workspace-\(index)"]).write(to: marker)
        let lock = slots.appending(component: "host-\(index).lock")
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        try #require(descriptor >= 0)
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return file
    }
    let first = try reserve(0)
    let second = try reserve(1)
    _ = NSApplication.shared
    let hub = Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
    let desktop = DesktopApp(hub: hub, background: true)
    let model = desktop.model
    model.checkedWelcome = true
    await model.refresh()
    defer { desktop.window?.close() }
    desktop.showDashboard()
    let window = try #require(desktop.window)
    window.appearance = NSAppearance(named: .aqua)
    window.setContentSize(NSSize(width: 1280, height: 820))
    func capture(_ page: RunModel.Page, _ name: String) async throws {
        model.page = page
        await model.refresh()
        try await Task.sleep(for: .seconds(1))
        let host = try #require(window.contentView?.superview)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: output.appending(component: name + ".png"))
    }
    try await capture(.runs, "Runs")
    #expect(model.simlessCounts?.builds == 2)
    #expect(model.simlessCounts?.hosts == 2)
    #expect(model.ledger.verifications?.count ?? 0 == history.count)
    window.setContentSize(NSSize(width: 1280, height: 980))
    try await capture(.limits, "Limits")

    // Send clicks to this test window only. These coordinates use its full frame in points.
    func click(_ x: CGFloat, _ y: CGFloat) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: x, y: window.frame.height - y),
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )
            )
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(240))
    }
    func edit(_ y: CGFloat, from previous: String, to replacement: String) async throws {
        try await click(989, y)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.string == previous)
        field.selectAll(nil)
        field.insertText(replacement, replacementRange: field.selectedRange())
    }
    try await edit(335, from: "2", to: "33")
    try await capture(.limits, "Invalid")
    try await click(1034, 128)
    #expect(try store.read().limits.simlessBuilds == 2)
    try await edit(335, from: "33", to: "3")
    try await edit(412, from: "4", to: "8")
    let original = try store.read().limits
    try #require(original.simlessBuilds == 2 && original.simlessHosts == 4)
    try await click(1034, 128)
    for _ in 0..<50 where model.busy { try await Task.sleep(for: .milliseconds(100)) }
    let saved = try RunStore(paths).read().limits
    try #require(saved.simlessBuilds == 3 && saved.simlessHosts == 8)
    let policy = try JSONDecoder().decode(
        [String: Int].self,
        from: Data(contentsOf: slots.appending(component: "limits.json"))
    )
    #expect(policy["simlessBuilds"] == 3 && policy["simlessHosts"] == 8)
    #expect(saved.parallel == original.parallel)
    window.setContentSize(NSSize(width: 1280, height: 820))
    try second.close()
    try await capture(.runs, "OneHost")
    #expect(model.simlessCounts?.builds == 2)
    #expect(model.simlessCounts?.hosts == 1)
    window.setContentSize(NSSize(width: 1280, height: 980))
    try await capture(.limits, "SavedLimits")
    #expect(model.ledger.limits == saved)
    try store.change { $0.limits.simlessBuilds = 1 }
    try await capture(.runs, "Lowered")
    #expect(model.simlessCounts?.builds == 2)
    #expect(model.simlessCounts?.hosts == 1)
    try first.close()
    try store.change {
        $0.limits.simlessBuilds = 32
        $0.limits.simlessHosts = 32
    }
    window.setContentSize(NSSize(width: 1040, height: 600))
    try await capture(.runs, "Compact")
    #expect(model.simlessCounts?.hosts == 0)
    #expect(model.simlessCounts?.builds == 2)
}
#endif
