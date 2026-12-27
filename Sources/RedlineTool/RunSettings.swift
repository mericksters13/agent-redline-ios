#if os(macOS)
import SwiftUI

struct RunSettings: View {
    let model: RunModel
    var motion = RunMotion()
    @State private var limits = RunLimits()
    @State private var draft = RunLimitDraft(RunLimits())
    @State private var remove: SimulatorRun?
    @State private var saved = false
    @State private var confirmEnded = false

    private var proposed: RunLimits? {
        model.page == .limits ? draft.applying(to: limits) : limits
    }

    private var reviewingSuggestion: Bool {
        model.page == .limits && model.ledger.setupPending == true
            && model.ledger.startingLimits(free: model.free) != model.ledger.limits
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(model.page == .limits ? "Limits for new runs" : "Cleanup")
                        .font(.title.weight(.semibold))
                    Spacer()
                    HStack(spacing: 12) {
                        if saved {
                            Label("Saved", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .transition(motion.reveal)
                        }
                        Button("Save settings") {
                            if let proposed { model.update(proposed) { saved = true } }
                        }
                        .runButton(primary: true).disabled(
                            proposed == nil || (proposed == model.ledger.limits && !reviewingSuggestion)
                        )
                    }
                    .animation(motion.change, value: saved)
                }
                Text(
                    model.page == .limits
                        ? "Redline checks this Mac before starting a run. Active runs continue."
                        : "Review files by session, including work in progress. Automatic cleanup is separate."
                )
                .foregroundStyle(.secondary).padding(.top, 7).padding(.bottom, 26)
                if model.belowMinimum, let free = model.free {
                    HStack {
                        RunIcon.warning.foregroundStyle(.orange)
                        RunDetail(
                            "Below cleanup target",
                            "You have \(free) GB free. The \(model.ledger.limits.minimumGB) GB target only affects automatic cleanup."
                        )
                        if model.page == .limits {
                            Button("Review cleanup") { model.page = .cleanup }.runButton()
                        }
                    }.runGroup().padding(.bottom, 20)
                }
                if model.page == .limits { thresholds } else { cleanup }
            }.runColumn()
        }
        .onChange(of: model.ledger.limits, initial: true) { _, new in
            limits = new
            draft = RunLimitDraft(reviewingSuggestion ? model.ledger.startingLimits(free: model.free) : new)
        }
        .onChange(of: proposed) { saved = false }
        .task(id: saved) {
            guard saved else { return }
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            saved = false
        }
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

    private var thresholds: some View {
        Group {
            Text("Run limits and cleanup").font(.headline).padding(.bottom, 10)
            RunLimitFields(draft: $draft, simless: (model.simlessCounts?.builds, model.simlessCounts?.hosts))
            Text("Redline starts one simulator build at a time. It waits during memory pressure.")
                .foregroundStyle(.secondary).padding(.top, 16)
            Text("Agent routing").font(.headline).padding(.top, 24).padding(.bottom, 10)
            HStack(spacing: 14) {
                Image(systemName: "arrow.triangle.swap").font(.title2).foregroundStyle(.secondary)
                RunDetail(
                    "Automatic fallback",
                    "If one destination is busy or unavailable, Redline tries the other for compatible tests and screenshots. Failed checks stay failed."
                )
            }.runGroup()
            Text("Disk space").font(.headline).padding(.top, 28).padding(.bottom, 10)
            Button {
                model.page = .cleanup
            } label: {
                HStack(spacing: 14) {
                    RunIcon.diskDetail
                    RunDetail(
                        model.free.map { "\($0) GB free" } ?? "Free space unknown",
                        "Review automatic cleanup and retained builds."
                    )
                    Text("Cleanup")
                    RunIcon.disclosure
                }.contentShape(.rect)
            }.buttonStyle(.plain).runGroup()
        }
    }

    private var sessionCleanup: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text("Ended sessions").font(.system(size: 14, weight: .medium))
                    if let count = model.lastCleanupCount {
                        HStack(spacing: 5) {
                            if count > 0 {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    .accessibilityHidden(true)
                                Text(count == 1 ? "Removed 1 temporary file." : "Removed \(count) temporary files.")
                            } else {
                                Text("No temporary files could be removed.")
                            }
                        }
                        .foregroundStyle(.secondary)
                        // Replace the previous confirmation when the count changes.
                        .id(count)
                        .transition(motion.reveal)
                    }
                }
                .animation(motion.change, value: model.lastCleanupCount)
                Text(
                    "Remove unchanged temporary files from ended sessions now, regardless of the cleanup target or automatic settings."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .padding(.vertical, 4)
            Button("Clean up now") { confirmEnded = true }.runButton()
                .alert("Clean up ended sessions?", isPresented: $confirmEnded) {
                    Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                    Button("Remove temporary files", role: .destructive) { model.cleanUpNow() }
                } message: {
                    Text("Remove eligible temporary files from all ended sessions. This cannot be undone.")
                }
        }.runGroup()
    }

    private var cleanup: some View {
        Group {
            SessionFilesSection(model: model)
            Text("Automatic cleanup").font(.headline).padding(.top, 28).padding(.bottom, 10)
            VStack(spacing: 0) {
                Toggle(isOn: $limits.cleanReleased) {
                    RunDetail("After a successful reset", "Remove only the build for that run.")
                }
                Divider()
                Toggle(isOn: $limits.cleanLowDisk) {
                    RunDetail(
                        "Below \(limits.minimumGB) GB free",
                        "Remove the oldest eligible builds first. New runs can start even if space stays low."
                    )
                }
                Divider()
                Toggle(isOn: $limits.cleanScratch) {
                    RunDetail(
                        "Registered temporary files",
                        "Remove unchanged files from ended sessions below \(limits.minimumGB) GB free."
                    )
                }
            }.toggleStyle(.switch).runGroup()
            TemporaryRouting(
                minimumGB: limits.minimumGB,
                enabled: Binding(
                    get: { limits.routeTemporary == true },
                    set: { limits.routeTemporary = $0 }
                )
            ).padding(.top, 10)
            sessionCleanup.padding(.top, 10)
            Text("Redline leaves worktrees, shared caches, pinned builds and saved reports alone.")
                .foregroundStyle(.secondary).padding(.top, 15)
            HStack {
                Text("Retained builds").font(.headline)
                Spacer()
                if let free = model.free { Text("\(free) GB free").foregroundStyle(.secondary) }
                Button {
                    model.page = .limits
                } label: {
                    HStack {
                        Text("Limits")
                        RunIcon.chevron
                    }
                }.buttonStyle(.plain)
            }.padding(.top, 26).padding(.bottom, 12)
            let builds = model.ledger.runs.filter { $0.released != nil && !$0.removedBuild }
            LazyVStack(alignment: .leading, spacing: 0) {
                if builds.isEmpty {
                    Text("No retained builds.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                }
                ForEach(builds) { run in
                    if run.id != builds.first?.id { Divider() }
                    HStack(spacing: 14) {
                        run.request.profile.icon(small: true)
                        RunDetail(
                            run.request.task,
                            run.reason
                                ?? (run.build == nil
                                    ? "Redline could not verify these files at release."
                                    : run.request.scheme + "   ·   " + run.request.deviceNames)
                        )
                        if run.keepBuild {
                            Label {
                                Text("Pinned")
                            } icon: {
                                RunIcon.archive
                            }
                        } else if run.build == nil {
                            Text("Needs review")
                        } else {
                            Button("Remove…") { remove = run }.runButton()
                        }
                    }
                }
            }.runGroup()
        }
    }
}

struct RunLimitFields: View {
    @Binding var draft: RunLimitDraft
    /// The simulator setup sheet only needs simulator settings.
    var simless: (builds: Int?, hosts: Int?)?
    @FocusState private var focused: String?

    var body: some View {
        VStack(spacing: 0) {
            limit("Simulator limit", "An iPhone and a Watch use two slots.", RunIcon.phoneDetail, $draft.parallel)
            if let simless {
                Divider()
                limit(
                    "Simless build limit",
                    "How many build folders Simless can keep on disk.",
                    RunIcon.folder,
                    $draft.simlessBuilds,
                    usage: simless.builds.map { "\($0) saved" } ?? "Usage unknown"
                )
                Divider()
                limit(
                    "Simless host limit",
                    "How many copies of the app can run in the background.",
                    RunIcon.cpu,
                    $draft.simlessHosts,
                    usage: simless.hosts.map { "\($0) running" } ?? "Usage unknown"
                )
            }
            Divider()
            limit(
                "Cleanup target",
                "Start optional cleanup below this amount of free space.",
                RunIcon.diskDetail,
                $draft.minimumGB,
                unit: "GB"
            )
            Divider()
            limit(
                "CPU limit",
                "Check CPU use for one second before starting.",
                RunIcon.cpu,
                $draft.cpuPercent,
                unit: "%",
                step: 5
            )
        }.runGroup()
    }

    private func limit(
        _ title: String,
        _ description: String,
        _ icon: Image,
        _ entry: Binding<RunLimitDraft.Entry>,
        usage: String? = nil,
        unit: String = "",
        step: Int = 1
    ) -> some View {
        let range = entry.wrappedValue.range
        let value = entry.wrappedValue.value
        let hint = "Enter a whole number from \(range.lowerBound) to \(range.upperBound)."
        return HStack(spacing: 12) {
            icon.foregroundStyle(.secondary)
            RunDetail(title, value == nil ? hint : description)
            if let usage {
                Text(usage).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            HStack(spacing: 4) {
                TextField(title, text: entry.text, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .focused($focused, equals: title)
                    .onSubmit { focused = nil }
                    .accessibilityLabel(unit.isEmpty ? title : "\(title) (\(unit))")
                    .accessibilityHint(hint)
                if !unit.isEmpty {
                    Text(unit).foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 9)
            .frame(width: 89, height: 30)
            .runSurface(radius: 6)
            .overlay {
                if value == nil || focused == title {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(value == nil ? Color.red : Color.primary, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .onTapGesture { focused = title }
            Stepper(
                title,
                onIncrement: value == range.upperBound ? nil : { entry.wrappedValue.adjust(by: step) },
                onDecrement: value == range.lowerBound ? nil : { entry.wrappedValue.adjust(by: -step) }
            )
            .labelsHidden()
            .disabled(value == nil)
            .accessibilityValue("\(entry.wrappedValue.text) \(unit)")
        }
    }
}
#endif
