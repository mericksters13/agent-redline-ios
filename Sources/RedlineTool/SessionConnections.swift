#if os(macOS)
import SwiftUI

struct SessionConnections: View {
    let model: RunModel
    var motion = RunMotion()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent connections").font(.headline)
                Spacer()
                Button("Check again") { Task { await model.checkConnections() } }
                    .runButton().disabled(model.checkingTrust || model.busy)
            }
            Text(
                "Hooks track sessions and check simulator starts. Redline checks report delivery separately below."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(.codex)
                Divider()
                row(.claude)
            }.runGroup()
            if !model.sessionLog.links.isEmpty {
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
                status(health)
                Spacer()
                if link == nil || health.needsRepair {
                    Button(link == nil ? "Connect" : "Repair") { model.track(agent, enabled: true) }
                        .runButton(primary: true)
                }
                if link != nil {
                    Button("Disconnect") { model.track(agent, enabled: false) }.runButton()
                }
            }
            Text(health.guidance(agent)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .waiting(let missing) = health {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { hookProgress(missing) }
                    VStack(alignment: .leading, spacing: 5) { hookProgress(missing) }
                }
                .font(.subheadline)
            }
            if link != nil && model.ledger.devices.isEmpty {
                Text("Add a device in Simulators to enable managed runs.").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 14)
        .animation(motion.change, value: health)
        .disabled(model.busy)
    }

    @ViewBuilder private func hookProgress(_ missing: [String]) -> some View {
        ForEach(SessionLink.events, id: \.self) { name in
            let received = !missing.contains(name)
            Label(name, systemImage: received ? "checkmark.circle.fill" : "circle")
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
