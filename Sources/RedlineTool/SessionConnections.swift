#if os(macOS)
import AppKit
import SwiftUI

struct SessionConnections: View {
    let model: RunModel
    var motion = RunMotion()
    @State private var profile: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.showingSetup ? "Permission checks" : "Agent connections").font(.headline)
                Spacer()
                Button("Check again") { Task { await model.checkConnections() } }
                    .runButton().disabled(model.checkingTrust || model.busy)
            }
            Text(
                model.showingSetup
                    ? "Hooks track activity and manage simulators. Redline checks again when you return."
                    : "Hooks track sessions and check simulator starts. Redline checks report delivery separately below."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(.codex)
                Divider()
                row(.claude)
            }.runGroup()
            if !model.sessionLog.links.isEmpty && !model.showingSetup {
                TemporaryRouting(
                    minimumGB: model.ledger.limits.minimumGB,
                    enabled: Binding(
                        get: { model.ledger.limits.routeTemporary == true },
                        set: { value in model.setRouting(value) }
                    )
                ).disabled(model.busy)
            }
        }
    }

    private func row(_ agent: Agent) -> some View {
        let link = model.sessionLog.links[agent.rawValue]
        let health = model.health(agent)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(agent.name).font(.system(size: 14, weight: .semibold))
                if model.showingSetup && health.permitsSetup {
                    Label("Checks passed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    status(health)
                }
                Spacer()
                if link == nil || health.needsRepair {
                    Button(link == nil ? "Connect" : "Repair") {
                        model.track(
                            agent,
                            enabled: true,
                            claudeFolder: agent == .claude && link == nil ? profile?.path : nil
                        )
                    }.runButton(primary: true)
                }
                if link != nil {
                    Button("Disconnect") { model.track(agent, enabled: false) }.runButton()
                }
            }
            if agent == .claude {
                let folder = link?.claudeFolder ?? profile?.path
                HStack {
                    Text(folder.map { "Profile · " + URL(filePath: $0).lastPathComponent } ?? "Default profile")
                        .foregroundStyle(.secondary).help(folder ?? "Claude Code’s default settings folder")
                    if link == nil {
                        Button {
                            chooseProfile()
                        } label: {
                            Text("Choose profile…").underline()
                        }
                        if profile != nil {
                            Button {
                                profile = nil
                            } label: {
                                Text("Use default").underline()
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .onChange(of: link?.id) { if link != nil { profile = nil } }
            }
            Text(health.guidance(agent)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if agent == .codex, case .review = health {
                Text("Codex remembers each approval. New or changed hooks need review before idle cleanup can run.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if case .waiting(let missing) = health, !health.permitsSetup || !model.showingSetup {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { hookProgress(missing) }
                    VStack(alignment: .leading, spacing: 5) { hookProgress(missing) }
                }
                .font(.subheadline)
                if !health.permitsSetup {
                    SetupCopyButton(
                        title: "Copy test prompt",
                        text: "Run pwd once and tell me the current folder. Do not edit files.",
                        primary: false
                    )
                }
            }
            if link != nil && model.ledger.devices.isEmpty && !model.showingSetup {
                Text("Add a device in Simulators to enable managed runs.").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 14)
        .animation(motion.change, value: health)
        .disabled(model.busy)
    }

    private func chooseProfile() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Claude Code profile"
        panel.message =
            "Choose the configuration folder you use with CLAUDE_CONFIG_DIR. Connect adds Redline hooks to its settings.json."
        panel.prompt = "Choose profile"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = AgentSettings.homeDirectory()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard SessionLink.isClaudeProfile(folder) else {
            model.error = "Choose a Claude Code configuration folder with settings.json or .claude.json."
            return
        }
        model.error = nil
        profile =
            folder.standardizedFileURL
                == AgentSettings.fileURL(for: .claude).deletingLastPathComponent().standardizedFileURL ? nil : folder
    }

    @ViewBuilder private func hookProgress(_ missing: [String]) -> some View {
        let checks = [
            ("SessionStart", "Chat"), ("UserPromptSubmit", "Prompt"), ("PreToolUse", "Tool started"),
            ("PostToolUse", "Tool finished"), ("Stop", "Reply"),
        ]
        let events = model.showingSetup ? checks : SessionLink.events.map { ($0, $0) }
        ForEach(events, id: \.0) { name, title in
            let received = !missing.contains(name)
            Label(title, systemImage: received ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(received ? Color.green : Color.secondary)
                .fixedSize()
                .accessibilityValue(received ? "Received" : "Waiting")
        }
    }

    @ViewBuilder private func status(_ health: ConnectionHealth) -> some View {
        switch health {
        case .ready:
            Label(health.title, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .checking, .disconnected, .waiting:
            Text(health.title).foregroundStyle(.secondary)
        default:
            Label(health.title, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
        }
    }
}

struct TemporaryRouting: View {
    let minimumGB: Int
    @Binding var enabled: Bool

    var body: some View {
        Toggle(isOn: $enabled) {
            RunDetail(
                "Clean up temporary files from commands",
                "Use private folders for supported commands. Clean ended sessions below \(minimumGB) GB free."
            )
        }
        .toggleStyle(.switch)
        .runGroup()
        .help(
            "Supports simple mktemp, Swift, Xcode, Python 3 and Node commands that use TMPDIR. Explicit paths stay in place."
        )
    }
}

struct SessionHistory: View {
    let model: RunModel
    var motion = RunMotion()

    var body: some View {
        if !model.sessionLog.sessions.isEmpty {
            HStack {
                Text("Recent sessions").font(.headline)
                Spacer()
                if model.page == .connections {
                    Button("Cleanup settings") { model.page = .cleanup }.runButton()
                }
            }.padding(.top, 22).padding(.bottom, 10)
            VStack(spacing: 0) {
                ForEach(model.sessionLog.sessions.prefix(10)) { session in
                    if model.sessionLog.sessions.first?.id != session.id { Divider() }
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Session \(session.id.uuidString.prefix(8))").foregroundStyle(.secondary)
                            ForEach(session.files, id: \.self) { path in
                                Label(path, systemImage: "doc").lineLimit(2).truncationMode(.middle)
                            }
                            if session.files.count == 50 { Text("Showing the first 50 paths.") }
                            if session.waitingForRelease == true {
                                Text("Waiting for the last simulator to be released.").foregroundStyle(.secondary)
                            }
                            if !session.scratch.isEmpty {
                                Button("Show temporary files in Finder") {
                                    NSWorkspace.shared.open(model.store.sessionFolder(session))
                                }.runButton()
                            }
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 14)
                    } label: {
                        HStack {
                            let agent = Agent(rawValue: session.agent)?.name ?? session.agent
                            RunDetail("\(agent) · \(session.project)", details(session))
                            Text(session.interrupted ? "Interrupted" : session.ended ? "Ended" : "Open")
                                .foregroundStyle(session.interrupted ? Color.orange : Color.secondary)
                                .contentTransition(.opacity)
                                .animation(motion.change, value: session.ended)
                                .animation(motion.change, value: session.interrupted)
                        }
                    }
                }
            }.runGroup()
            Text("Project edits stay in place. Redline keeps files when a session is interrupted.")
                .foregroundStyle(.secondary).padding(.top, 10)
        }
    }

    private func details(_ session: AgentSession) -> String {
        let remaining =
            session.scratch.count + session.temporaryCount
            + model.ledger.runs.filter { $0.trackingSession == session.id }
            .reduce(0) { $0 + $1.scratch.count }
        var parts = [session.files.count == 1 ? "1 edited file" : "\(session.files.count) edited files"]
        if let block = session.simulatorBlock { parts.insert("Simulator blocked. " + block, at: 0) }
        if remaining > 0 {
            parts.append(remaining == 1 ? "1 temporary file" : "\(remaining) temporary files")
        }
        if session.waitingForRelease == true {
            parts.append("Waiting for release")
        } else if session.waitingForCleanup == true && remaining > 0 {
            parts.append("Kept")
        }
        if session.removed > 0 {
            parts.append(
                session.removed == 1 ? "1 temporary file removed" : "\(session.removed) temporary files removed"
            )
        }
        return parts.joined(separator: "  ·  ")
    }
}
#endif
