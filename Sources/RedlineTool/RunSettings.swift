#if os(macOS)
import SwiftUI

struct RunSettings: View {
    let model: RunModel
    @State private var limits = RunLimits()
    @State private var remove: SimulatorRun?

    var body: some View {
        Form {
            if model.page == .limits {
                Section("Start new runs") {
                    Stepper("Simulator limit: \(limits.parallel)", value: $limits.parallel, in: 1...4)
                    Stepper("Minimum free space: \(limits.minimumGB) GB", value: $limits.minimumGB, in: 1...1000)
                    Stepper("Pause at \(limits.cpuPercent)% CPU use", value: $limits.cpuPercent, in: 10...100, step: 5)
                }
                Text(
                    "An iPhone and Watch use two slots. Redline samples CPU use for one second before starting. The Mac app also listens for memory warnings. Active runs continue."
                ).foregroundStyle(.secondary)
            } else {
                Section("Automatic cleanup") {
                    Toggle("Remove this run’s build after a successful reset", isOn: $limits.cleanReleased)
                    Toggle(
                        "Remove oldest eligible builds below \(limits.minimumGB) GB free",
                        isOn: $limits.cleanLowDisk
                    )
                    Toggle("Remove registered temporary files when the session ends", isOn: $limits.cleanScratch)
                }
                Text(
                    "Every finished run resets its simulator. Cleanup leaves worktrees, shared folders, pinned builds and saved reports alone."
                ).foregroundStyle(.secondary)
            }
            Button("Save settings") { model.update(limits) }.disabled(limits == model.ledger.limits)
            if model.page == .cleanup {
                Section("Retained builds") {
                    let builds = model.ledger.runs.filter { $0.released != nil && !$0.removedBuild }
                    if builds.isEmpty { Text("No retained builds.").foregroundStyle(.secondary) }
                    ForEach(builds) { run in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(run.request.task).font(.headline)
                                Text(run.request.profile.label).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if run.keepBuild {
                                Text("Pinned")
                            } else if run.build == nil {
                                Text("Needs review")
                            } else {
                                Button("Remove…") { remove = run }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { limits = model.ledger.limits }
        .onChange(of: model.ledger.limits) { _, new in limits = new }
        .alert(
            "Remove this build?",
            isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
            presenting: remove
        ) { run in
            Button("Remove build", role: .destructive) {
                model.perform { try $0.removeBuild(run.id, trigger: .manual) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { run in
            Text("Remove only the build for \(run.request.task). This cannot be undone.")
        }
    }
}
#endif
