#if os(macOS)
import AppKit
import SwiftUI

struct RunInspector: View {
    let model: RunModel
    let run: SimulatorRun
    @State private var confirm = false

    private var title: String {
        if run.request.pairsWatch { return "iPhone + Apple Watch" }
        return run.request.companion == nil ? run.request.profile.label : "Two simulators"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.title3.bold())
                        Text(run.request.scheme).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if run.phase == .queued {
                        Button("Cancel request") { model.perform { _ = try $0.cancel(run.id) } }
                    } else if run.phase == .running || run.phase == .isolated {
                        Button(run.phase == .running ? "Finish run" : "Retry reset") { confirm = true }
                            .buttonStyle(.bordered)
                            .alert(
                                run.deviceIDs.count == 2 ? "Erase both simulators?" : "Erase this simulator?",
                                isPresented: $confirm
                            ) {
                                Button("Erase and reset", role: .destructive) {
                                    model.perform { _ = try $0.finish(run.id, retry: run.phase == .isolated) }
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    "Redline saves reports first, then erases all apps and data on every simulator in this reservation."
                                )
                            }
                    }
                }
                Divider()
                if run.phase == .running {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(run.deviceIDs, id: \.self) { member in
                            RunSnapshot(store: model.store, run: run, member: member)
                        }
                    }
                    if run.pairID != nil {
                        Label("Paired at launch", systemImage: "link").foregroundStyle(.secondary)
                    }
                    Divider()
                } else if run.released != nil, let reports = run.archivedReports {
                    Label("Reset complete", systemImage: "checkmark.circle.fill").font(.headline)
                    ForEach(run.deviceIDs, id: \.self) { member in
                        if let device = model.ledger.devices.first(where: { $0.id == member }) {
                            HStack {
                                Label(device.profile.label, systemImage: device.profile.icon)
                                Spacer()
                                Text("Erased").foregroundStyle(.secondary)
                            }
                        }
                    }
                    LabeledContent("Reports and drafts saved", value: String(reports))
                    if run.pairID != nil { LabeledContent("Watch pair", value: "Unpaired") }
                    Divider()
                }
                if let issue = run.buildError { Text(issue).foregroundStyle(.red) }
                if let reason = run.reason { Text(reason) }
                if run.phase == .queued {
                    Text(
                        (run.waitingUntil ?? .distantPast) > .now
                            ? "The agent is waiting for a slot."
                            : "Repeat the same command to retry this request."
                    )
                    .foregroundStyle(.secondary)
                }
                if run.phase == .isolated {
                    ForEach(run.deviceIDs, id: \.self) { member in
                        if let device = model.ledger.devices.first(where: { $0.id == member }) {
                            HStack {
                                Label(device.profile.label, systemImage: device.profile.icon)
                                Spacer()
                                Text("Held").foregroundStyle(.orange)
                            }
                        }
                    }
                    Text(
                        "Resolve the issue and check that Xcode has stopped using these devices before retrying the reset."
                    )
                }
                LabeledContent("Agent", value: run.request.agent)
                LabeledContent("Session", value: run.request.session)
                LabeledContent("Project", value: URL(filePath: run.request.project).lastPathComponent)
                LabeledContent("Tracked files", value: String(run.scratch.count))
                if run.device != nil {
                    Divider()
                    Button("Show run folder", systemImage: "folder") {
                        NSWorkspace.shared.open(model.store.folder(run.id))
                    }
                    if run.removedBuild {
                        Text("Build removed").foregroundStyle(.secondary)
                    } else {
                        Button(
                            run.keepBuild ? "Unpin build" : "Keep build",
                            systemImage: run.keepBuild ? "pin.slash" : "pin"
                        ) {
                            model.perform { store in
                                try store.change { ledger in
                                    let i = try ledger.index(run.id)
                                    guard !ledger.runs[i].removedBuild else {
                                        throw RunProblem("Build already removed.")
                                    }
                                    ledger.runs[i].keepBuild = !run.keepBuild
                                }
                            }
                        }
                    }
                }

            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(white: 0.115)).environment(\.colorScheme, .dark)
    }
}
#endif
