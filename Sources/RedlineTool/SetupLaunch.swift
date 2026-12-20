#if os(macOS)
import AppKit
import SwiftUI

struct SetupLaunch: View {
    let model: RunModel
    let app: SetupProject?
    let pair: Bool
    var prepare: (() async throws -> Void)? = nil
    var launched: (SimulatorRun) -> Void

    @State private var primary: SimulatorProfile?
    @State private var companion: SimulatorProfile?
    @State private var loaded = false
    @State private var activity: String?
    @State private var waiting: SimulatorRun?
    @State private var cancelled = false
    @State private var editingLimits = false
    @State private var draft = RunLimitDraft(RunLimits())
    @State private var originalLimits = RunLimits()

    private var limits: RunLimits { model.ledger.startingLimits(free: model.free) }

    private var compatible: [SimulatorProfile] {
        model.profiles.filter {
            $0.supportsApp(
                minimum: app?.minimumOS ?? "18.0",
                phone: app?.supportsPhone ?? true,
                pad: app?.supportsPad ?? false
            )
        }
    }

    private var companions: [SimulatorProfile] {
        guard primary?.type.hasPrefix("iPhone-") == true, app?.supportsWatch == true else { return compatible }
        return compatible + model.profiles.filter(\.isWatch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if app == nil {
                Text("Try a sample recipe app on a dedicated iPhone simulator. No project or agent connection needed.")
                    .font(.system(size: 15)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let activity {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(activity)
                }
            } else if let waiting {
                RunDetail("Waiting to run", waiting.reason ?? "Waiting for a simulator.").runGroup()
                Button("Cancel request") { cancelled = true }.runButton()
            } else if !loaded {
                ProgressView("Checking Xcode…")
            } else if editingLimits {
                limitEditor
            } else if let primary {
                settings(primary)
            } else {
                RunDetail(
                    "No compatible simulator software",
                    "This app needs iOS \(app?.minimumOS ?? "18.0") or later. Downloading simulator software can use several gigabytes."
                )
                HStack {
                    Button("Download iOS runtime") { download(watch: false) }.runButton(primary: true)
                    Button("Check again") { Task { await reload() } }.runButton()
                }
            }
        }.task { await reload() }.onDisappear { cancelled = true }
    }

    @ViewBuilder private func settings(_ profile: SimulatorProfile) -> some View {
        let wanted = [profile] + (pair ? [companion].compactMap { $0 } : [])
        let missing = model.ledger.missingDevices(wanted)
        let first = Binding(
            get: { profile },
            set: {
                primary = $0
                model.setupIntent.primary = $0
                restoreCompanion()
            }
        )
        VStack(spacing: 15) {
            if pair {
                HStack(spacing: 16) {
                    deviceList("First device", compatible, selected: profile) { first.wrappedValue = $0 }
                    deviceList("Second device", companions, selected: companion) {
                        companion = $0
                        model.setupIntent.companion = $0
                    }
                }
                if app?.supportsWatch == true && profile.type.hasPrefix("iPhone-")
                    && !companions.contains(where: \.isWatch)
                {
                    Button("Download watchOS runtime") { download(watch: true) }.runButton()
                }
            } else {
                Picker("Simulator", selection: first) {
                    ForEach(compatible, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Limits for this Mac").font(.headline)
                    Text(
                        "\(limits.parallel) at once · Keep \(limits.minimumGB) GB free · Pause at \(limits.cpuPercent)% CPU"
                    )
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Edit limits") {
                    originalLimits = model.ledger.limits
                    draft = RunLimitDraft(limits)
                    editingLimits = true
                }.runButton()
            }
        }.padding(.vertical, 18).runGroup()
        if limits.parallel < (pair ? 2 : 1) {
            Text("Two devices need two simulator slots. Review your limit or run one device.").foregroundStyle(.orange)
        } else if model.free.map({ $0 < limits.minimumGB }) ?? true {
            let detail = model.free.map {
                "Free at least \(limits.minimumGB - $0) GB to keep \(limits.minimumGB) GB available."
            }
            RunDetail("Check free space", detail ?? "Redline cannot read free space. Check disk access.")
            Button("Review cleanup") { showCleanup() }.runButton()
        } else {
            Text(
                missing == 0
                    ? "Redline will reuse dedicated simulators. Finishing a run erases their apps and data."
                    : "Redline will create \(missing == 1 ? "one dedicated simulator" : "two dedicated simulators"). Finishing the run erases simulator apps and data."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(app == nil ? "Run demo" : (pair ? "Run on both devices" : "Run my app")) {
                    start(profile, proposed: limits)
                }.runButton(primary: true).disabled(pair && companion == nil)
            }
        }
    }

    private func deviceList(
        _ title: String,
        _ profiles: [SimulatorProfile],
        selected: SimulatorProfile?,
        choose: @escaping (SimulatorProfile) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ScrollViewReader { proxy in
                List(
                    profiles,
                    id: \.self,
                    selection: Binding(get: { selected }, set: { if let value = $0 { choose(value) } })
                ) { profile in
                    Text(profile.label).lineLimit(1).help(profile.label)
                }
                .listStyle(.bordered).frame(height: 116)
                .accessibilityLabel(title)
                .onChange(of: selected, initial: true) { _, value in
                    if let value { proxy.scrollTo(value) }
                }
            }
        }.frame(maxWidth: .infinity)
    }

    private var limitEditor: some View {
        let proposed = draft.applying(to: originalLimits)
        let changed = model.ledger.limits != originalLimits
        return VStack(alignment: .leading, spacing: 16) {
            Text("Limits for new runs").font(.headline)
            RunLimitFields(draft: $draft)
            if changed {
                Text("The limits changed. Cancel and review the new values.").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingLimits = false }.runButton()
                Button("Save limits") {
                    guard let proposed, model.ledger.limits == originalLimits else { return }
                    model.update(proposed) { editingLimits = false }
                }.runButton(primary: true).disabled(changed || proposed == nil)
            }
        }.disabled(model.busy)
    }

    private func showCleanup() {
        do {
            try model.store.saveIntent(model.setupIntent)
            model.ledger = try model.store.read()
            model.page = .cleanup
            model.showingSetup = false
        } catch { model.error = error.localizedDescription }
    }

    private func reload() async {
        loaded = false
        await model.refresh()
        if model.checkingCatalog {
            while model.checkingCatalog && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        } else {
            await model.catalog()
        }
        guard !Task.isCancelled else { return }
        primary =
            compatible.first { $0 == model.setupIntent.primary }
            ?? SimulatorProfile.preferred(in: compatible, managed: model.ledger.devices)
        restoreCompanion()
        loaded = true
    }

    private func restoreCompanion() {
        guard pair else { return }
        companion = companions.first { $0 == model.setupIntent.companion } ?? primary
    }

    private func download(watch: Bool) {
        guard !model.busy else { return }
        activity = "Downloading simulator software with Xcode…"
        model.error = nil
        model.busy = true
        Task {
            defer {
                model.busy = false
                activity = nil
            }
            do {
                try await RunStore.installRuntime(watch: watch)
                await reload()
            } catch { model.error = error.localizedDescription }
        }
    }

    private func start(_ profile: SimulatorProfile, proposed: RunLimits) {
        guard !model.busy, waiting == nil else { return }
        let original = model.ledger.limits
        let key = UUID().uuidString
        let request = RunRequest(
            key: key,
            session: "Setup " + key,
            agent: "Redline",
            task: app?.name ?? "Redline Demo",
            project: app?.project.path ?? "",
            scheme: app?.scheme ?? "RedlineDemo",
            profile: profile,
            companion: pair ? companion : nil
        )
        model.error = nil
        activity = "Preparing the simulator and building the app…"
        model.busy = true
        cancelled = false
        Task {
            defer {
                if activity != nil { model.busy = false }
                activity = nil
                waiting = nil
            }
            do {
                guard app != nil || model.demoRoot != nil else {
                    throw RunProblem("Reinstall the app to include the demo.")
                }
                try await prepare?()
                var run = try await model.store.startSetupRun(
                    request,
                    original: original,
                    suggested: proposed,
                    demo: app == nil ? model.demoRoot : nil
                )
                while run.phase == .queued {
                    activity = nil
                    waiting = run
                    model.busy = false
                    repeat {
                        try await Task.sleep(for: .seconds(2))
                        guard model.showingSetup, model.setupIntent.goal.usesSimulator, !cancelled else {
                            _ = try? model.store.cancel(run.id)
                            return
                        }
                    } while model.busy
                    model.busy = true
                    activity = "Starting the app…"
                    run = try await model.store.retrySetupRun(run.request)
                }
                await model.refresh()
                model.selection = run.id
                guard run.phase == .running else {
                    throw RunProblem(run.buildError ?? run.reason ?? "The run stopped. Check Runs for details.")
                }
                guard !cancelled else { return }
                launched(run)
            } catch { if !cancelled { model.error = error.localizedDescription } }
        }
    }
}
#endif
