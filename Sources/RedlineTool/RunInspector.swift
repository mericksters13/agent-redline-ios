#if os(macOS)
import AppKit
import SwiftUI

struct RunInspector: View {
    let model: RunModel
    let run: SimulatorRun
    let highlighted: Bool
    @State private var confirming: SimulatorRun.Phase?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Run details").font(.headline)
                Spacer()
                switch run.phase {
                case .running, .queued, .isolated:
                    Button(actionTitle) { confirming = run.phase }.runButton()
                default: EmptyView()
                }
            }.runPanelBar(horizontalInset: 23)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Label {
                        Text(run.phase.rawValue.capitalized)
                    } icon: {
                        run.phase.icon(small: true)
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(run.phase.color(for: scheme))
                    .statusHighlight(highlighted)
                    Text(run.request.task).font(.title2.weight(.semibold))
                        .textSelection(.enabled).padding(.top, 8)
                    Text(run.request.scheme + "   /   " + run.request.agent).foregroundStyle(.secondary)
                        .padding(.top, 5).padding(.bottom, 18)
                    details
                    Divider().padding(.vertical, 12)
                    VStack(spacing: 13) {
                        LabeledContent("Session", value: run.request.isSetup ? "Quick setup" : run.request.session)
                        LabeledContent("Project", value: URL(filePath: run.request.project).lastPathComponent)
                        if run.device != nil { LabeledContent("Tracked files", value: String(run.scratch.count)) }
                    }.textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(23)
            }
            if run.device != nil || run.phase == .queued {
                Divider()
                footer.runPanelBar(horizontalInset: 23)
            }
        }
        .alert(
            confirmTitle,
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { phase in
            Button(phase == .queued ? "Cancel request" : "Erase and reset", role: .destructive) {
                model.perform { store in
                    if phase == .queued {
                        _ = try store.cancel(run.id)
                    } else {
                        _ = try store.finish(run.id, retry: phase == .isolated)
                    }
                }
            }
            Button(phase == .queued ? "Keep waiting" : "Cancel", role: .cancel) {}
        } message: { phase in
            if phase == .queued {
                Text("Remove this request from the queue. Active runs continue.")
            } else {
                Text(
                    "Redline saves reports and drafts first, then erases all apps and data on every simulator in this reservation."
                )
            }
        }
        .onChange(of: run.phase) { confirming = nil }
    }

    private var actionTitle: String {
        if run.phase == .queued { return "Cancel request" }
        return run.phase == .isolated ? "Retry reset" : "Finish run"
    }

    private var confirmTitle: String {
        if confirming == .queued { return "Cancel this request?" }
        return run.request.companion == nil ? "Erase this simulator?" : "Erase both simulators?"
    }

    @ViewBuilder private var details: some View {
        if run.phase == .running {
            HStack(alignment: .top, spacing: 12) {
                ForEach(run.deviceIDs, id: \.self) { member in
                    RunSnapshot(store: model.store, run: run, member: member)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 19)
            .background(.primary.opacity(0.026)).runSurface()
            HStack {
                Button("Open Simulator") { model.openSimulator() }.runButton()
                if run.pairID != nil {
                    Label {
                        Text("Paired at launch")
                    } icon: {
                        RunIcon.link
                    }
                }
                Spacer()
                Text(run.deviceIDs.count == 1 ? "1 simulator" : "2 simulators")
            }.font(.subheadline).foregroundStyle(.secondary).padding(.top, 14)
            if run.sessionBoot == true, run.bootedAt != nil {
                Text(
                    "After 30 minutes without chat or tool activity, Redline checks for unfinished work before erasing this simulator."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            }
        } else if let saved = run.archivedReports, run.released != nil {
            VStack(alignment: .leading, spacing: 13) {
                Text("Reset complete").font(.headline)
                deviceRows("Erased", color: SimulatorRun.Phase.running.color(for: scheme))
                LabeledContent("Reports and drafts saved", value: String(saved))
                if run.pairID != nil { LabeledContent("Watch pair", value: "Unpaired") }
            }
        } else if run.phase == .queued || run.phase == .isolated {
            let held = run.phase == .isolated
            VStack(alignment: .leading, spacing: 12) {
                Text(held ? "Review required" : "Waiting to start").font(.headline)
                if let reason = run.reason { Text(reason).textSelection(.enabled) }
                deviceRows(held ? "Held" : "Waiting", color: held ? .orange : .secondary)
                if held {
                    Text(
                        "Resolve the issue and check that Xcode has stopped using these devices before retrying the reset."
                    )
                } else if run.waitingForBoot {
                    Text(
                        "Redline will start this simulator automatically when a slot is free and your Mac meets the limits. Keep the session open."
                    )
                } else if (run.waitingUntil ?? .distantPast) > .now {
                    Text("The agent is waiting for a slot.")
                } else {
                    Text("Repeat the same command to retry this request.")
                }
            }
            .foregroundStyle(.secondary).padding(17).frame(maxWidth: .infinity, alignment: .leading).runSurface()
        } else {
            deviceRows(run.phase.rawValue.capitalized, color: .secondary)
        }
        if let problem = run.buildError {
            Text(problem).foregroundStyle(.red).textSelection(.enabled).padding(.top, 12)
        }
        if let reason = run.reason, run.phase != .queued, run.phase != .isolated {
            Text(reason).textSelection(.enabled).padding(.top, 12)
        }
    }

    private func deviceRows(_ value: String, color: Color) -> some View {
        ForEach(Array(run.request.profiles.enumerated()), id: \.offset) { _, profile in
            HStack {
                profile.icon(small: true)
                Text(profile.label)
                Spacer()
                Text(value).foregroundStyle(color)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            if run.phase == .queued {
                Button {
                    model.page = .limits
                } label: {
                    Label {
                        Text("View limits")
                    } icon: {
                        RunIcon.slidersSmall
                    }
                }.runButton()
                Spacer()
                Button("View simulators") { model.page = .simulators }.buttonStyle(.plain)
            } else {
                Button {
                    NSWorkspace.shared.open(model.store.folder(run.id))
                } label: {
                    Label {
                        Text("Show run folder")
                    } icon: {
                        RunIcon.folder
                    }
                }.runButton()
                Spacer()
                if run.removedBuild {
                    Text("Build removed").foregroundStyle(.secondary)
                } else {
                    Button {
                        model.perform { store in
                            try store.change { ledger in
                                let i = try ledger.index(run.id)
                                guard !ledger.runs[i].removedBuild else { throw RunProblem("Build already removed.") }
                                ledger.runs[i].keepBuild = !run.keepBuild
                            }
                        }
                    } label: {
                        Label {
                            Text(run.keepBuild ? "Unpin build" : "Keep build")
                        } icon: {
                            RunIcon.archive
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
#endif
