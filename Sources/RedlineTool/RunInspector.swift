#if os(macOS)
import AppKit
import SwiftUI

struct RunInspector: View {
    let model: RunModel
    let run: SimulatorRun
    @State private var confirm = false
    @State private var preview: NSImage?
    @State private var loading = false
    @State private var previewError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(run.request.profile.label).font(.headline)
                        Text(run.request.scheme).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if run.phase == .queued {
                        Button("Cancel request") { model.perform { _ = try $0.cancel(run.id) } }
                    } else if run.phase == .running || run.phase == .isolated {
                        Button(run.phase == .running ? "Finish run" : "Retry reset") { confirm = true }
                            .buttonStyle(.bordered)
                            .alert("Erase this simulator?", isPresented: $confirm) {
                                Button("Erase and reset", role: .destructive) {
                                    model.perform { _ = try $0.finish(run.id, retry: run.phase == .isolated) }
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    "Redline saves reports first. All apps and data on this dedicated simulator will be erased."
                                )
                            }
                    }
                }
                Divider()
                if run.phase == .running {
                    if let preview {
                        Image(nsImage: preview).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 290)
                            .clipShape(.rect(cornerRadius: 18))
                            .accessibilityLabel("Simulator snapshot")
                    }
                    if let previewError { Text(previewError).foregroundStyle(.secondary) }
                    if loading { ProgressView().controlSize(.small) }
                    Button("Refresh snapshot", systemImage: "arrow.clockwise") { Task { await snapshot() } }
                        .disabled(loading)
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
                    Text(
                        "Redline kept this simulator out of the queue for safety. Check Xcode before retrying."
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
        .task(id: run.phase) { if run.phase == .running { await snapshot() } }
    }

    private func snapshot() async {
        loading = true
        defer { loading = false }
        do {
            let data = try await Self.capture(model.store, run)
            preview = NSImage(data: data)
            previewError = nil
        } catch {
            preview = nil
            previewError = error.localizedDescription
        }
    }

    @concurrent private static func capture(_ store: RunStore, _ run: SimulatorRun) async throws -> Data {
        try RunXcode(store: store).snapshot(run)
    }
}
#endif
