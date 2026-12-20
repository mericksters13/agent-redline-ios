#if os(macOS)
import AppKit
import SwiftUI

struct SetupReport: View {
    let model: RunModel
    let hub: Hub
    let app: SetupProject
    let phone: Bool
    @State private var loaded = false
    @State private var edit: SetupProjectEdit?
    @State private var applied: SetupProjectEdit?
    @State private var choices: [HubMessage.Chat]?
    @State private var chat: HubMessage.Chat?
    @State private var showAllChats = false
    @State private var connecting = false
    @State private var phones: [HubStatus.Phone] = []
    @State private var check: FirstReportCheck?
    @State private var connection = FirstReportCheck.Connection.connecting
    @State private var progress = FirstReportCheck.Progress.waiting
    @State private var addedHook = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !loaded {
                if model.error == nil { ProgressView("Checking your app…") }
            } else if let edit {
                RunDetail("Review changes", edit.preview).textSelection(.enabled).runGroup()
                Button("Apply changes") { change(edit, undo: false) }.runButton(primary: true)
            } else if let check {
                test(check)
            } else if let chat {
                HStack {
                    RunDetail("Send to \(agentName(chat))", chat.title)
                    Spacer()
                    Button("Change chat") { resetChat() }.runButton()
                }.runGroup()
                if phone {
                    phoneSetup(chat)
                } else if applied == nil, let device = model.ledger.runningAppForReport(app)?.device {
                    Button("Use running app") {
                        register(chat) { start(device.uuidString, chat) }
                    }.runButton(primary: true)
                } else {
                    SetupLaunch(
                        model: model,
                        app: app,
                        pair: false,
                        prepare: {
                            try await FirstReportCheck.register(app, chat: chat, hub: hub, phone: false)
                        },
                        launched: { run in
                            guard let device = run.device, run.bundle == app.bundleID else {
                                model.error =
                                    "The app that launched has a different identifier. Check your Debug target."
                                return
                            }
                            start(device.uuidString, chat)
                        }
                    )
                }
            } else if let choices {
                if choices.isEmpty {
                    RunDetail(
                        "Open a chat for this project",
                        "Start a chat in Codex or Claude Code in this project folder. Redline will check again automatically."
                    )
                } else {
                    RunDetail(
                        "Choose a chat",
                        "Redline will watch this app for reports. You review the screenshot before sending."
                    )
                    ForEach(choices.indices, id: \.self) { index in
                        let item = choices[index]
                        Button("\(agentName(item)) · \(item.title)") {
                            chat = item
                            model.error = nil
                        }.runButton()
                    }
                }
            } else {
                ProgressView("Finding chats for this project…")
            }
            if let applied, check == nil, !connecting {
                Button("Undo project changes") { change(applied, undo: true) }.runButton()
            }
        }
        .task {
            do {
                guard !phone || app.supportsPhoneReports else {
                    throw RunProblem(
                        "Choose an iPhone target with the same Debug app identifier on the simulator and device."
                    )
                }
                edit = try await Self.inspect(app, kit: model.demoRoot)
                loaded = true
            } catch { model.error = error.localizedDescription }
        }
        .task(id: loaded && edit == nil && chat == nil) {
            guard loaded, edit == nil, chat == nil else { return }
            repeat {
                let result = await FirstReportCheck.choices(for: app, paths: hub.paths)
                guard !Task.isCancelled else { return }
                choices = result
                if result.count == 1 && !showAllChats { chat = result.first }
                if !result.isEmpty { return }
                try? await Task.sleep(for: .seconds(4))
            } while !Task.isCancelled
        }
        .onDisappear { if check != nil { hub.setFirstReport(nil) } }
    }

    @concurrent private static func inspect(_ app: SetupProject, kit: URL?) async throws -> SetupProjectEdit? {
        // This source build predates the first release with a three-tap test.
        try app.integration(bundledKit: Update.version == "0.3.0" ? kit : nil)
    }

    @concurrent private static func revert(_ plan: SetupProjectEdit) async throws {
        try plan.undo()
    }

    private func change(_ plan: SetupProjectEdit, undo: Bool) {
        guard !model.busy else { return }
        model.busy = true
        model.error = nil
        Task {
            defer { model.busy = false }
            do {
                if undo {
                    try await Self.revert(plan)
                } else {
                    model.ledger = try await model.store.applyReportSetup(plan, for: app)
                }
                applied = undo ? nil : plan
                edit = undo ? plan : nil
                resetChat()
                showAllChats = false
            } catch { model.error = error.localizedDescription }
        }
    }

    private func agentName(_ chat: HubMessage.Chat) -> String {
        Agent(rawValue: chat.agent)?.name ?? chat.agent
    }

    private func resetChat() {
        if check != nil { hub.setFirstReport(nil) }
        check = nil
        showAllChats = true
        connecting = false
        chat = nil
        choices = nil
    }

    private func register(_ chat: HubMessage.Chat, then: @escaping () -> Void) {
        guard !model.busy else { return }
        model.busy = true
        model.error = nil
        Task {
            defer { model.busy = false }
            do {
                try await FirstReportCheck.register(app, chat: chat, hub: hub, phone: phone)
                then()
            } catch { model.error = error.localizedDescription }
        }
    }

    private func supports(_ device: HubStatus.Phone) -> Bool {
        if case .ready(let apps) = device.phoneState { return apps.contains(app.bundleID) }
        return false
    }

    @ViewBuilder private func phoneSetup(_ chat: HubMessage.Chat) -> some View {
        if !app.supportsPhone {
            Text("Choose an app that supports iPhone.")
        } else if !connecting {
            RunDetail(
                "Allow phone reports",
                "Redline will look for paired phones and allow reports over your local network."
            )
            Button("Connect iPhone") { register(chat) { connecting = true } }.runButton(primary: true)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if phones.isEmpty {
                    RunDetail(
                        "Pair your iPhone",
                        "Connect and unlock your iPhone. Accept the trust prompt if it appears."
                    )
                }
                ForEach(phones, id: \.udid) { device in
                    if supports(device) {
                        Button("Use \(device.name)") { start(device.udid, chat) }.runButton(primary: true)
                    } else {
                        RunDetail(device.name, device.phoneState?.shortDescription ?? device.state)
                    }
                }
                xcodeSteps(installed: phones.contains(where: supports))
                Text("Keep both devices on the same network. Allow local network access when asked.").foregroundStyle(
                    .secondary
                )
                Button("Check again") { hub.refreshReportDevices() }.runButton()
            }.task {
                var cycle = 0
                while !Task.isCancelled {
                    phones = hub.statusSnapshot().phones
                    cycle += 1
                    if cycle.isMultiple(of: 6), cycle <= 150, !phones.contains(where: supports) {
                        hub.refreshReportDevices()
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    @ViewBuilder private func xcodeSteps(installed: Bool) -> some View {
        RunDetail(
            installed ? "If Redline is missing, rebuild the app" : "Run the app from Xcode",
            "Choose your iPhone in Xcode and click Run. Look for Redline in the app."
        )
        Button("Open project in Xcode") { NSWorkspace.shared.open(app.project) }.runButton()
        DisclosureGroup("If Xcode asks for signing or Developer Mode") {
            VStack(alignment: .leading, spacing: 12) {
                RunDetail(
                    "Signing",
                    "Select the app target in Xcode. In Signing & Capabilities, choose your team."
                )
                RunDetail(
                    "Developer Mode",
                    "On your iPhone, open Settings > Privacy & Security > Developer Mode."
                )
                RunDetail(
                    "Restart the iPhone",
                    "Turn on Developer Mode and tap Restart. After restart, unlock the phone, tap Enable and enter your passcode."
                )
            }.padding(.top, 8)
        }
    }

    private func start(_ device: String, _ chat: HubMessage.Chat) {
        let target = FirstReportCheck(
            worktree: app.reportWorktree,
            bundleID: app.bundleID,
            device: device,
            chat: chat
        )
        progress = .waiting
        connection = .connecting
        check = target
        hub.setFirstReport(target)
    }

    @ViewBuilder private func test(_ target: FirstReportCheck) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            RunDetail("Destination in \(agentName(target.chat))", target.chat.title).runGroup()
            switch progress {
            case .waiting:
                if phone && connection != .previewRequested {
                    if connection == .addressWritten {
                        RunDetail(
                            "Check the app on your iPhone",
                            "If you see Redline, tap it and select an element. Allow local network access if asked."
                        )
                    } else {
                        ProgressView("Connecting to the app…")
                    }
                    xcodeSteps(installed: true)
                    Button("Check again") { hub.refreshReportDevices() }.runButton()
                } else if connection == .previewRequested {
                    RunDetail("Send a test report", "Check the screenshot and destination, then tap Send test.")
                } else if connection == .addressWritten {
                    Button("Open Simulator") { model.openSimulator() }.runButton()
                    RunDetail(
                        "Send a test report",
                        "Tap Redline, tap an element, then check the screenshot and tap Send test."
                    )
                } else {
                    ProgressView("Connecting to the app…")
                    Button("Check again") { hub.refreshReportDevices() }.runButton()
                }
                if connection == .addressWritten {
                    Text(
                        "If Send test is missing, update the Redline package and run your Debug build again. Version 0.3.0 lacks this button."
                    )
                    .foregroundStyle(.secondary)
                }
                Button("Choose another chat") { resetChat() }.runButton()
            case .onMac:
                RunDetail(
                    "Received on this Mac",
                    "Waiting for the chat to take the report. Check Connections if this takes a while."
                )
            case .unavailable:
                RunDetail(
                    "The Mac kept your report",
                    "The selected chat is unavailable. You can review and send a new test."
                )
                Button("Choose another chat") { resetChat() }.runButton()
            case .nextMessage:
                RunDetail(
                    "Received on this Mac",
                    "Send a message in the selected chat so the agent can collect your report."
                )
                if target.chat.agent == Agent.codex.rawValue {
                    if addedHook {
                        Text(
                            "In Codex, choose Review hooks at startup or type /hooks. Check Report delivery under UserPromptSubmit before approving it."
                        )
                    } else {
                        Text("If needed, add the Codex hook that collects reports when you send a message.")
                        Button("Enable report delivery") { enableDelivery() }.runButton()
                    }
                }
            case .handedOver:
                RunDetail("The chat took the report", "Check the selected chat for your note and annotated screenshot.")
                Button("I see the note and screenshot") { finish() }.runButton(primary: true)
            }
        }.task {
            while !Task.isCancelled {
                connection = hub.reportConnection(target)
                let result = await target.progress(in: hub.paths)
                guard !Task.isCancelled else { return }
                if progress == .waiting && result != .waiting { hub.setFirstReport(nil) }
                progress = result
                if result == .handedOver { return }
                if result == .waiting && !target.matches(device: target.device, bundle: app.bundleID) {
                    hub.setFirstReport(nil)
                    check = nil
                    model.error = "The test expired. Start a new test."
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func enableDelivery() {
        guard !model.busy else { return }
        model.busy = true
        model.error = nil
        Task {
            defer { model.busy = false }
            do {
                try await FirstReportCheck.enableCodexDelivery()
                addedHook = true
            } catch { model.error = error.localizedDescription }
        }
    }

    private func finish() {
        do {
            try model.store.saveIntent(nil)
            model.ledger = try model.store.read()
            model.page = .runs
            model.showingSetup = false
        } catch { model.error = error.localizedDescription }
    }
}
#endif
