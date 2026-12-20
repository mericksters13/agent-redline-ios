#if os(macOS)
import AppKit
import Testing
@testable import RedlineTool

/// Exercise the real dashboard with a new store.
///
/// Never connect it to the user's inbox.
@Test @MainActor func firstLaunchProof() async throws {
    guard let directory = ProcessInfo.processInfo.environment["REDLINE_SETUP_PROOF"] else { return }
    let output = URL(filePath: directory, directoryHint: .isDirectory)
    let paths = HubPaths(root: output.appending(component: UUID().uuidString))
    let hub = Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")), apps: [])
    _ = NSApplication.shared
    let desktop = DesktopApp(hub: hub, background: true)
    let model = desktop.model
    desktop.showDashboard()
    let window = try #require(desktop.window)
    defer { window.close() }
    window.setContentSize(NSSize(width: 1120, height: 760))
    window.appearance = NSAppearance(named: .aqua)
    let host = try #require(window.contentView)
    func capture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: output.appending(component: name + ".png"))
    }
    for _ in 0..<70 {
        if !model.profiles.isEmpty || model.error != nil { break }
        try await Task.sleep(for: .milliseconds(200))
    }
    try await capture("welcome")
    try #require(model.showingSetup && model.ledger.runs.isEmpty && model.sessionLog.links.isEmpty)
    // Coordinates are points in the reference image, scaled to the window's content bounds.
    func click(_ name: String, _ x: CGFloat, _ y: CGFloat, on sheet: NSWindow? = nil) async throws {
        let target = sheet ?? window
        let p = NSPoint(
            x: x * host.bounds.width / 940,
            y: (target.contentView?.bounds.height ?? 0) - y * host.bounds.width / 940
        )
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ kind: NSEvent.EventType, _ time: Double) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: kind,
                    location: p,
                    modifierFlags: [],
                    timestamp: time,
                    windowNumber: target.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )
            )
        }
        let up = try event(.leftMouseUp, now + 0.05)
        print("Sending", name)
        fflush(nil)
        target.sendEvent(try event(.leftMouseDown, now))
        target.sendEvent(up)
        try await Task.sleep(for: .milliseconds(450))
        print("Click", name, model.setupIntent.goal, model.showingSetup, model.page, model.error ?? "")
    }

    if let demo = ProcessInfo.processInfo.environment["REDLINE_DEMO_PROOF"] {
        model.demoRoot = URL(filePath: demo, directoryHint: .isDirectory)
        let xcode = RunXcode(store: model.store)
        let before = try xcode.inventory().devices.values.flatMap { $0.map(\.udid) }
        defer {
            // Only dispose of this test's new devices, after checking ownership and reset.
            if let ledger = try? model.store.read() {
                for item in ledger.devices where !before.contains(item.id) {
                    if let run = ledger.occupant(item.id), run.phase == .running {
                        _ = try? model.store.finish(run.id)
                    }
                    if (try? xcode.inventory().ready(item)) == true,
                        let state = try? model.store.read(), state.occupant(item.id) == nil
                    {
                        _ = try? xcode.simctl(["delete", item.id.uuidString])
                    }
                }
            }
        }
        let project = ProcessInfo.processInfo.environment["REDLINE_PROJECT_PROOF"]
        let pair = ProcessInfo.processInfo.environment["REDLINE_PAIR_PROOF"] == "1"
        let prefix = project == nil ? "" : (pair ? "pair-" : "own-")
        if let project {
            let app = paths.root.appending(component: "Sample")
            try FileManager.default.copyItem(at: URL(filePath: project), to: app)
            model.setupIntent.project = app.path
            try await click(pair ? "Run on two devices" : "Run my app", 86, pair ? 177 : 141)
            try await Task.sleep(for: .seconds(3))
            try await capture(prefix + "proposal")
            try #require(model.setupIntent.scheme != nil)
            try await click(pair ? "Run on both devices" : "Run my app", 803, pair ? 530 : 482)
        } else {
            try await click("Run demo", 802, 465)
        }
        try #require(model.busy || model.ledger.runs.first != nil || model.error != nil)
        try await capture(prefix + "building")
        for _ in 0..<300 {
            if !model.showingSetup || model.error != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        try await Task.sleep(for: .seconds(3))
        try await capture(prefix + "launch-progress")
        try #require(model.error == nil, "\(model.error ?? "")")
        let run = try #require(model.selected)
        try #require(run.phase == .running && !model.showingSetup)
        try #require(model.ledger.devices.count == (pair ? 2 : 1) && model.sessionLog.links.isEmpty)
        let device = try #require(run.device)
        var snapshot = try xcode.snapshot(run, member: device)
        for _ in 0..<12 {
            guard RunSnapshot.isBlank(snapshot) else { break }
            try await Task.sleep(for: .seconds(2))
            snapshot = try xcode.snapshot(run, member: device)
        }
        try #require(!RunSnapshot.isBlank(snapshot))
        try snapshot.write(to: output.appending(component: prefix + "demo.png"))
        try await Task.sleep(for: .seconds(3))
        if pair {
            let companion = try #require(run.companionDevice)
            let second = try xcode.snapshot(run, member: companion)
            try #require(!RunSnapshot.isBlank(second))
            try second.write(to: output.appending(component: prefix + "second.png"))
        }
        try await capture(prefix + "running")
        try await click("Finish run", 859, 30)
        try await capture(prefix + "confirm")
        if let sheet = window.attachedSheet, let view = sheet.contentView {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: output.appending(component: prefix + "confirm-sheet.png"))
            print("Sheet", view.bounds)
            func confirmButton(_ current: NSView) -> NSButton? {
                if let button = current as? NSButton, button.title == "Erase and reset" { return button }
                for child in current.subviews { if let b = confirmButton(child) { return b } }
                return nil
            }
            let button = try #require(confirmButton(view))
            button.performClick(nil)
            print("Click Erase and reset")
        }
        for _ in 0..<90 {
            if try model.store.read().runs.first?.phase == .finished { break }
            try await Task.sleep(for: .seconds(1))
        }
        await model.refresh()
        try await capture(prefix + "finished")
        try #require(model.selected?.phase == .finished)
        return
    }

    try await click("Run my app", 82, 141)
    try await capture("project")
    try #require(model.setupIntent.goal == .run)
    try await click("Run on two devices", 85, 177)
    try #require(model.setupIntent.goal == .pair)
    try await click("Send a report", 89, 231)
    try #require(model.setupIntent.goal == .report)
    try await click("Use my iPhone", 80, 266)
    try #require(model.setupIntent.goal == .phone)
    try await click("Connect an agent", 88, 319)
    try await capture("agents")
    try #require(model.setupIntent.goal == .track)
    try await click("Manage cleanup", 75, 354)
    try await capture("cleanup")
    try #require(model.setupIntent.goal == .clean)
    try await click("Finish later", 865, 36)
    try await capture("paused")
    try #require(!model.showingSetup && model.ledger.setupPending == true)

    try await click("Resume setup", 61, 266)
    try #require(model.showingSetup && model.setupIntent.goal == .clean)
    try await click("Enable low disk cleanup", 810, 372)
    try await click("Save settings", 794, 431)
    try await capture("saved")
    try #require(model.ledger.limits.cleanLowDisk && model.page == .cleanup)
    try await click("Runs", 52, 116)
    try await click("Try the demo", 509, 383)
    try #require(model.showingSetup && model.setupIntent.goal == .demo)
    try await Task.sleep(for: .seconds(2))
    try await click("Edit limits", 783, 380)
    try await capture("limits")
    let previous = model.ledger.limits
    try await click("Lower CPU limit", 819, 454)
    try #require(try model.store.read().limits == previous)
    try await click("Save limits", 805, 508)
    try await capture("limits-saved")
    try #require(model.ledger.limits.cpuPercent == previous.cpuPercent - 5)
    try #require(try model.store.read().limits == model.ledger.limits)
    try #require(model.showingSetup && model.setupIntent.goal == .demo)
    model.demoRoot = ProcessInfo.processInfo.environment["REDLINE_KIT_PROOF"].map { URL(filePath: $0) }
    let sample = SetupProjectTests()
    let app = try sample.nestedWorkspace()
    defer { withExtendedLifetime(sample) {} }
    let projectFolder = try #require(app.targetProject).deletingLastPathComponent()
    model.setupIntent.project = app.project.path
    try await click("Run my app", 83, 141)
    try await Task.sleep(for: .seconds(2))
    try await capture("own")
    try #require(model.setupIntent.scheme == "Plain")
    try await click("Run on two devices", 91, 177)
    try await Task.sleep(for: .seconds(2))
    try await capture("pair")
    try await click("Send a report", 91, 231)
    try await capture("apply")
    try #require(model.error == nil, "\(model.error ?? "")")

    // Only exercise settings writes inside a disposable test home.
    let home = AgentSettings.homeDirectory()
    guard home.deletingLastPathComponent().path == output.path,
        home.lastPathComponent.hasPrefix("Sandbox-"),
        home.resolvingSymlinksInPath().path == home.path,
        home.path != FileManager.default.homeDirectoryForCurrentUser.path
    else { return }
    let fake = home.appending(path: ".claude/sessions")
    try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
    let record: [String: Any] = [
        "name": "Recipe review", "cwd": projectFolder.path,
        "pid": getpid(), "kind": "interactive", "sessionId": UUID().uuidString,
        "messagingSocketPath": fake.appending(component: "absent").path,
    ]
    try JSONSerialization.data(withJSONObject: record).write(to: fake.appending(component: "recipe.json"))
    // This simulator already had the app before setup added Redline.
    let profile = try #require(model.profiles.first { !$0.isWatch })
    let simulator = ManagedSimulator(id: UUID(), name: "Test simulator", profile: profile)
    let request = RunRequest(
        key: "old",
        session: "old",
        agent: "Redline",
        task: app.name,
        project: app.project.path,
        scheme: app.scheme,
        profile: profile
    )
    var old = SimulatorRun(request: request)
    old.phase = .running
    old.device = simulator.id
    old.bundle = app.bundleID
    try model.store.change {
        $0.devices.append(simulator)
        $0.runs.append(old)
    }
    model.ledger = try model.store.read()
    try await click("Apply changes", 345, model.demoRoot == nil ? 467 : 488)
    try await Task.sleep(for: .seconds(2))
    try await capture("chat")
    try #require(try app.integration() == nil)
    try #require(await FirstReportCheck.choices(for: app, paths: paths).count == 1)
    try await click("Finish later", 865, 36)
    try #require(!model.showingSetup && model.ledger.setupPending == true)
    try await click("Resume setup", 61, 266)
    try #require(model.showingSetup && model.setupIntent.goal == .report)
    try await Task.sleep(for: .seconds(2))
    try await capture("resumed-report")
    try #require(model.ledger.runningAppForReport(app) == nil)
    try #require(model.ledger.runs.first { $0.id == old.id }?.phase == .running)
    try model.store.change {
        $0.runs.removeAll { $0.id == old.id }
        $0.devices.removeAll { $0.id == simulator.id }
    }
    model.ledger = try model.store.read()
    try await click("Use my iPhone", 80, 266)
    try await Task.sleep(for: .seconds(1))
    try await capture("phone")
    let flag = paths.root.appending(component: "local-only")
    try Data().write(to: flag)
    try await click("Connect iPhone", 335, 484)
    try await Task.sleep(for: .seconds(1))
    try await capture("pairing")
    try #require(!hub.localOnly)
    try #require(ProjectHistory.all(paths)[app.bundleID]?.folder == projectFolder.path)
    hub.phoneDidChange(
        .init(udid: "example", name: "Test iPhone", model: "iPhone"),
        state: .ready(apps: [app.bundleID])
    )
    try await Task.sleep(for: .seconds(2))
    try await capture("ready-phone")
    try await click("Use Test iPhone", 347, 354)
    let chosen = try #require(hub.firstReportChat(device: "example", bundleID: app.bundleID))
    try #require(chosen == record["sessionId"] as? String)
    let token = hub.issueToken(device: "example", bundleID: app.bundleID)
    let address = HubMessage.Address(device: "example", hosts: [], port: 0, token: token, firstReportChatID: chosen)
    hub.installed(address, for: app.bundleID)
    let nonces = HubMessage.Nonces(app: "test-app", hub: "test-mac")
    var requestChats = HubMessage.ChatsRequest(
        kind: "chats",
        device: "example",
        bundleID: app.bundleID,
        proof: HubMessage.proof(.app, token: token, nonces: nonces),
        sourceFile: projectFolder.appending(path: "Plain/App.swift").path
    )
    try #require(await hub.chats(requestChats, nonces: nonces).firstReportChatID == chosen)
    try await Task.sleep(for: .seconds(2))
    try await capture("rebuild-phone")
    requestChats.firstReportChatID = chosen
    try #require(await hub.chats(requestChats, nonces: nonces).firstReportChatID == chosen)
    hub.installed(address, for: app.bundleID)
    try await Task.sleep(for: .seconds(2))
    try await capture("send-test")
    let folder = try fileInboxReport(
        "20261004-132000-\(UUID().uuidString)",
        bundleID: app.bundleID,
        in: paths,
        listing: [
            "app": ["sourceFile": projectFolder.appending(path: "Plain/App.swift").path], "firstReportTest": true,
            "destination": ["agent": "claude", "chat": chosen],
        ],
        device: "example"
    )
    try await Task.sleep(for: .seconds(2))
    try await capture("received")
    try #require(hub.firstReportChat(device: "example", bundleID: app.bundleID) == nil)
    try ChatDelivery.save(.init(agent: .claude, chat: chosen, title: "Recipe review", kind: .sent), in: folder)
    try await Task.sleep(for: .seconds(2))
    try await capture("handoff")
    try await click("I see the note and screenshot", 364, 484)
    try #require(!model.showingSetup && model.ledger.setupDismissed == true)
    try await click("Start a run", 682, 31)
    try #require(model.showingSetup && model.setupIntent.goal == .run)
    try await Task.sleep(for: .seconds(1))
    try await click("Connect an agent", 89, 319)
    try await click("Connect Claude Code", 797, 429)
    for _ in 0..<40 {
        if !model.busy { break }
        try await Task.sleep(for: .milliseconds(200))
    }
    try await capture("claude")
    try #require(model.linkedAgents == [.claude])
    try await click("Connect Codex", 797, 325)
    try await Task.sleep(for: .seconds(2))
    try await capture("connected")
    try #require(Set(model.linkedAgents) == [.codex, .claude])
}
#endif
