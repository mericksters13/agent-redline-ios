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
                companion = pair ? $0 : nil
            }
        )
        VStack(spacing: 15) {
            Picker("Simulator", selection: first) {
                ForEach(compatible, id: \.self) { Text($0.label).tag($0) }
            }
            if pair {
                Picker("Second device", selection: $companion) {
                    ForEach(companions, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                if app?.supportsWatch == true && profile.type.hasPrefix("iPhone-")
                    && !companions.contains(where: \.isWatch)
                {
                    Button("Download watchOS runtime") { download(watch: true) }.runButton()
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
                Button("Edit limits") { settingsPage(.limits) }.runButton()
            }
        }.padding(.vertical, 18).runGroup()
        if limits.parallel < (pair ? 2 : 1) {
            Text("Two devices need two simulator slots. Review your limit or run one device.").foregroundStyle(.orange)
        } else if model.free.map({ $0 < limits.minimumGB }) ?? true {
            let detail = model.free.map {
                "Free at least \(limits.minimumGB - $0) GB to keep \(limits.minimumGB) GB available."
            }
            RunDetail("Check free space", detail ?? "Redline cannot read free space. Check disk access.")
            Button("Review cleanup") { settingsPage(.cleanup) }.runButton()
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

    private func settingsPage(_ page: RunModel.Page) {
        do {
            try model.store.saveIntent(model.setupIntent)
            model.ledger = try model.store.read()
            model.page = page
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
        primary = SimulatorProfile.preferred(in: compatible, managed: model.ledger.devices)
        companion = pair ? primary : nil
        loaded = true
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
