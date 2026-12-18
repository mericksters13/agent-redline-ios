#if os(macOS)
import AppKit
import SwiftUI

private enum Mark {
    static let red = Color(red: 1, green: 0.271, blue: 0.227)
}

struct ConnectionsView: View {
    let model: HubWindowModel
    let runs: RunModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SessionConnections(model: runs)
                SessionHistory(model: runs)
                Divider().padding(.vertical, 28)
                Text("Report delivery").font(.title.weight(.semibold))
                Text(model.reach).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 7)
                heading("Devices")
                VStack(spacing: 0) {
                    if model.devices.isEmpty {
                        VStack(spacing: 4) {
                            Label {
                                Text("No connected devices")
                            } icon: {
                                RunIcon.phoneDetail.foregroundStyle(.secondary)
                            }.font(.system(size: 14, weight: .medium))
                            Text("Open a Debug build on a paired iPhone or a simulator to send a report.")
                                .foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 76)
                    }
                    ForEach(model.devices) { device in
                        if model.devices.first?.id != device.id { Divider() }
                        DeviceRowView(device: device)
                    }
                }.runGroup()
                heading("Tailscale")
                TailscaleRowView(row: model.tailscale, perform: model.perform).runGroup()
                heading("Agents")
                VStack(spacing: 0) {
                    if model.agents.isEmpty {
                        Text(model.checkedAgents ? "Redline found no installed agents." : "Checking installed agents…")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 62)
                    }
                    ForEach(model.agents) { agent in
                        if model.agents.first?.id != agent.id { Divider() }
                        AgentRowView(agent: agent)
                    }
                }.runGroup()
            }.runColumn()
        }
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 26).padding(.bottom, 10)
    }
}

struct ReportInbox: View {
    let model: HubWindowModel

    @State private var selection: [Inbox.Removal] = []
    @State private var confirming = false

    var body: some View {
        Group {
            if model.reports.isEmpty {
                ContentUnavailableView {
                    Label("No reports yet", systemImage: "tray")
                } description: {
                    Text("Send a report from a connected iPhone or simulator to see it here.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .disabled(model.updatingReports)
        .alert(
            selection.count == 1 ? "Move this report to Trash?" : "Move \(selection.count) reports to Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) {
                model.trashReports(selection)
                selection = []
            }
            Button("Cancel", role: .cancel) { selection = [] }
        } message: {
            Text(
                "This moves the local reports, screenshots and notes to Trash. Chats and pending reports stay in place."
            )
        }
        .alert(
            "Reports",
            isPresented: Binding(
                get: { model.removalMessage != nil },
                set: { if !$0 { model.removalMessage = nil } }
            )
        ) {
            Button("OK") { model.removalMessage = nil }
        } message: {
            Text(model.removalMessage ?? "")
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Recent reports").font(.title.weight(.semibold))
                    Spacer()
                    if model.updatingReports { ProgressView().controlSize(.small) }
                    Menu("Clear reports") {
                        Button("Delivered reports older than 7 days…") { prepare(days: 7) }
                        Button("Delivered reports older than 30 days…") { prepare(days: 30) }
                        Divider()
                        Button("All delivered reports…") { prepare() }
                    }.fixedSize()
                }
                Text("Open a report to review its screenshots, notes and destination.")
                    .foregroundStyle(.secondary).padding(.top, 7).padding(.bottom, 24)
                VStack(spacing: 0) {
                    ForEach(model.reports) { report in
                        if model.reports.first?.id != report.id { Divider() }
                        HStack(spacing: 12) {
                            ReportRowView(report: report)
                            if report.isWaiting {
                                Color.clear.frame(width: 26, height: 30).accessibilityHidden(true)
                            } else {
                                Button {
                                    prepare(row: report)
                                } label: {
                                    Image(systemName: "trash").frame(width: 26, height: 30)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Move this report to Trash")
                                .accessibilityLabel("Move report from \(report.device) to Trash")
                            }
                        }
                    }
                }.runGroup()
            }.runColumn()
        }
    }

    private func prepare(row: HubWindowModel.ReportRow? = nil, days: Int? = nil) {
        Task {
            let cutoff = days.map { Date.now.addingTimeInterval(-TimeInterval($0) * 86400) }
            selection = await model.prepareRemoval(row: row, before: cutoff)
            confirming = !selection.isEmpty
        }
    }
}

/// Whether reports reach this Mac from other networks over Tailscale, and the one thing to do next.
private struct TailscaleRowView: View {
    let row: TailscaleSetup.Row
    let perform: (TailscaleSetup.Row.Action) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "globe")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Send from anywhere")
                        .font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                    Text(row.state)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let detail = row.detail {
                    Text(detail)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action = row.action, let title = row.actionTitle {
                    Button(title) { perform(action) }
                        .runButton()
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 15)
        .accessibilityElement(children: .contain)
    }
}

/// A device: its name, kind and state, and when it last sent a report.
private struct DeviceRowView: View {
    let device: HubWindowModel.DeviceRow

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.isSimulator ? "iphone.gen3.badge.play" : "iphone.gen3")
                .font(.body)
                .frame(width: 24)
                .opacity(device.isActive ? 1 : 0.5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.system(size: 14, weight: .medium))
                    .opacity(device.isActive ? 1 : 0.5)
                // Not dimmed: for a phone that can't take reports, this says why.
                details
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 15)
        .accessibilityElement(children: .combine)
    }

    /// "iPhone 17 Pro · Ready · last report 5 minutes ago", the time kept current by the system.
    private var details: Text {
        let base = Text(verbatim: "\(device.kind) · \(device.state)")
        guard let lastReport = device.lastReport else { return base }
        return Text("\(base) · last report \(Text(.currentDate, format: .reference(to: lastReport)))")
    }
}

/// An agent: whether reports reach its chats now, and when they don't all, what happens to them
/// meanwhile and what to do.
private struct AgentRowView: View {
    let agent: HubWindowModel.AgentRow
    /// The command was copied; reset when it changes.
    @State private var isCopied = false
    /// The button's Terminal didn't open; reset when the command changes.
    @State private var couldNotOpen = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(agent.health == .broken ? Mark.red : Color.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(agent.name)
                        .font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                    Text(agent.state)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let advice = agent.advice {
                    Text(advice)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let command = agent.command {
                    HStack(spacing: 4) {
                        Text(verbatim: command)
                            .font(.body.monospaced())
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                            isCopied = true
                        } label: {
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.body)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Copy the command")
                        .accessibilityLabel("Copy command")
                    }
                }
                if let need = agent.terminalFix, let title = agent.terminalFixTitle {
                    Button(title) { couldNotOpen = !ClaudeCLI.openInTerminal(need) }
                        .runButton()
                        .help("Run \(ClaudeCLI.command(for: need)) in Terminal")
                        .padding(.top, 2)
                    if couldNotOpen {
                        Text("Couldn't open Terminal. Copy the command and run it there.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 15)
        // Its own elements, so VoiceOver reaches both the copy button and the Terminal button.
        .accessibilityElement(children: .contain)
        .onChange(of: agent.command) {
            isCopied = false
            couldNotOpen = false
        }
    }

    /// Shaped apart from the round note numbers, so a failure doesn't read as one more note.
    private var symbol: String {
        switch agent.health {
        case .checking: "circle.dotted"
        case .working: "checkmark.circle"
        case .limited: "pause.circle"
        case .broken: "exclamationmark.triangle"
        }
    }
}

/// A report: its first snapshot, where it went and its first notes.
///
/// Clicking opens it.
private struct ReportRowView: View {
    let report: HubWindowModel.ReportRow

    var body: some View {
        Button {
            ReportWindows.show(report)
        } label: {
            row
        }
        .buttonStyle(RunRowButtonStyle())
    }

    /// "Test iPhone · 2 minutes ago", the time kept current by the system, and "over Tailscale"
    /// for a report sent from away from the Mac's network.
    private var source: Text {
        let base = Text("\(report.device) · \(Text(.currentDate, format: .reference(to: report.receivedAt)))")
        return report.viaTailscale ? Text("\(base) · over Tailscale") : base
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: report.thumbnail)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                source
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                DestinationText(report: report)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                ForEach(report.notes.prefix(3), id: \.number) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        NoteNumber(number: note.number)
                        Text(note.text)
                            .font(.body)
                            .lineLimit(2)
                    }
                }
                if report.notes.count > 3 {
                    Text("\(report.notes.count - 3) more")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            RunIcon.disclosure.foregroundStyle(.secondary).frame(height: 100)
        }
        .padding(.vertical, 16)
        .contentShape(Rectangle())
    }
}

/// Where a report went, "Claude Code · Fix the paywall", with the agent dimmed while it waits.
struct DestinationText: View {
    let report: HubWindowModel.ReportRow

    var body: some View {
        Text(
            "\(Text(report.agent).foregroundStyle(report.isWaiting ? .secondary : .primary))\(Text(" · ").foregroundStyle(.secondary))\(report.chat)"
        )
    }
}

/// A note's number as the phone draws it: white on a red dot.
struct NoteNumber: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, number < 10 ? 0 : 4)
            .frame(minWidth: 15, minHeight: 15)
            .background(Capsule().fill(Mark.red))
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
    }
}

/// A report's first snapshot, small, decoded off the main actor.
private struct Thumbnail: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.primary.opacity(0.045)
            }
        }
        .frame(width: 56, height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(
                Color.primary.opacity(0.12),
                lineWidth: 1
            )
        )
        .task(id: url) {
            image = nil
            guard let url else { return }
            image = await Thumbnails.load(url, maxPixels: 240)
        }
    }
}
#endif
