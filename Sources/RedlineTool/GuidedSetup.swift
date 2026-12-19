#if os(macOS)
import SwiftUI

/// First launch and the optional walkthrough in Agent workflow share the same steps.
struct GuidedSetup: View {
    enum Step: Int, CaseIterable {
        case welcome, workflow, limits, simulator, verify

        var label: String {
            switch self {
            case .welcome: "Welcome"
            case .workflow: "Agent permissions"
            case .limits: "Mac limits"
            case .simulator: "Simulator"
            case .verify: "Check setup"
            }
        }
    }

    let model: RunModel
    var motion = RunMotion()
    @State private var step = Step.welcome
    @State private var manual = false
    @State private var busy = false
    @State private var problem: String?
    @State private var original = RunLimits()
    @State private var draft = RunLimitDraft(RunLimits())
    @State private var checked: ManagedSimulator?
    @State private var agents: [HubWindowModel.AgentRow]?
    @State private var checkedLinks: [String: SessionLink]?
    @State private var reservationError: String?

    private let cores = ProcessInfo.processInfo.activeProcessorCount
    private let memory = Int(ProcessInfo.processInfo.physicalMemory >> 30)

    private var limits: RunLimits? { draft.applying(to: original) }

    var body: some View {
        HStack(spacing: 0) {
            rail
            VStack(spacing: 0) {
                HStack {
                    Text("Step \(step.rawValue + 1) of \(Step.allCases.count)").foregroundStyle(.secondary)
                    Spacer()
                    if !verified {
                        Button("Finish later") { leaveSetup(completed: false) }
                            .runButton()
                    }
                }.padding(.horizontal, 26).frame(height: 64)
                Divider()
                GeometryReader { space in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            switch step {
                            case .welcome: welcome
                            case .workflow:
                                heading(
                                    "Connect your agents",
                                    "Choose Codex, Claude Code or both. Each connected agent must pass."
                                )
                                SessionConnections(model: model)
                                if let error = model.error {
                                    Text(error).foregroundStyle(.red)
                                }
                                Divider()
                                if manual || model.permissionsReady {
                                    SetupInstructions(manual: manual)
                                } else {
                                    DisclosureGroup("Project setup instructions") {
                                        SetupInstructions(manual: false)
                                    }
                                }
                                if !model.sessionLog.links.isEmpty {
                                    TemporaryRouting(
                                        minimumGB: model.ledger.limits.minimumGB,
                                        enabled: Binding(
                                            get: { model.ledger.limits.routeTemporary == true },
                                            set: { model.setRouting($0) }
                                        )
                                    )
                                }
                            case .limits: thresholds
                            case .simulator: simulator
                            case .verify: verification
                            }
                        }
                        .frame(maxWidth: 656, alignment: .leading)
                        .padding(.vertical, 24).padding(.horizontal, 28)
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                    }
                    // Start each step at the top with its own entrance.
                    .modifier(RunPageEntrance())
                    .id(step)
                }
                Divider()
                footer
            }.runSurface(radius: 12)
        }
        .padding([.vertical, .trailing], 8)
        .background(.primary.opacity(0.04))
        .background(.background)
        .ignoresSafeArea(.container, edges: .top)
        .disabled(busy || model.busy)
        .onAppear {
            if model.ledger.setupPending == true && step == .welcome { step = .workflow }
        }
        .onChange(of: model.sessionLog.links) {
            if step == .verify && agents != nil { invalidateChecks() }
        }
        .onChange(of: model.ledger.limits) {
            if step == .verify { invalidateChecks() }
        }
        .onChange(of: model.ledger.devices) {
            if let checked, !model.ledger.devices.contains(checked) { invalidateChecks() }
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 4) {
            RedlineWordmark().padding(.leading, 9).padding(.top, 39).padding(.bottom, 36)
            ForEach(Step.allCases, id: \.self) { item in
                let current = item == step
                let past = item.rawValue < step.rawValue
                HStack(spacing: 12) {
                    Group {
                        if past {
                            Image(systemName: "checkmark").foregroundStyle(.green)
                                .transition(motion.reduced ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
                        } else {
                            Text("\(item.rawValue + 1)")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .frame(width: 21, height: 21)
                    .background(.primary.opacity(current ? 0.1 : 0), in: .circle)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.16)) }
                    Text(item.label).fontWeight(current ? .semibold : .regular)
                    Spacer()
                }
                .foregroundStyle(current ? .primary : .secondary)
                .padding(.horizontal, 10).frame(height: 39)
                .background(.primary.opacity(current ? 0.065 : 0), in: .rect(cornerRadius: 8))
                .animation(motion.change, value: step)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
            Spacer()
            Label("On this Mac", systemImage: "desktopcomputer")
                .font(.subheadline).foregroundStyle(.secondary).padding(10)
        }
        .padding(.horizontal, 15).padding(.bottom, 8).frame(width: 222)
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var welcome: some View {
        Group {
            heading(
                "Welcome to Redline",
                "Connect Codex or Claude Code, set limits for this Mac and check that Redline can reserve a simulator."
            )
            VStack(spacing: 12) {
                method(
                    false,
                    title: "Use an agent",
                    detail: "Copy a setup prompt into Codex or Claude Code.",
                    icon: RunIcon.terminalTitle
                )
                method(
                    true,
                    title: "Set up manually",
                    detail: "Follow the instructions and run commands yourself.",
                    icon: RunIcon.sliders
                )
            }
            Text("You can reopen setup from Agent workflow at any time.").foregroundStyle(.secondary)
        }
    }

    private func method(_ value: Bool, title: String, detail: String, icon: Image) -> some View {
        Button {
            manual = value
        } label: {
            HStack(spacing: 16) {
                icon.frame(width: 22)
                RunDetail(title, detail)
                Image(systemName: manual == value ? "largecircle.fill.circle" : "circle")
                    .font(.title3).foregroundStyle(manual == value ? .primary : .secondary)
            }.padding(.vertical, 6).runGroup()
                .overlay {
                    RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(manual == value ? 0.75 : 0))
                }
                .animation(motion.feedback, value: manual)
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(manual == value ? .isSelected : [])
    }

    private var thresholds: some View {
        let suggested = original.suggested(memoryGB: memory, cores: cores, freeGB: model.free)
        return Group {
            heading(
                "Set limits for this Mac",
                "Redline checks these limits before starting a run. Active runs continue."
            )
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(
                        "\(memory) GB memory · \(cores) CPU cores · \(model.free.map { "\($0) GB free" } ?? "Disk space unknown")"
                    ).font(.headline)
                    Text(
                        "Suggested limits · \(suggested.parallel) \(suggested.parallel == 1 ? "simulator" : "simulators") · \(suggested.minimumGB) GB free · \(suggested.cpuPercent)% CPU"
                    )
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Use suggested") { draft = RunLimitDraft(suggested) }.runButton().disabled(limits == suggested)
            }
            RunLimitFields(draft: $draft)
            if original.cleanLowDisk {
                Text("Low disk cleanup is on. Raising the minimum may remove eligible builds.").foregroundStyle(
                    .secondary
                )
            }
            if let free = model.free, let minimum = draft.minimumGB.value, free < minimum {
                Label("Free space is below your minimum. New runs will wait.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text("You can change these later in Limits. File cleanup has separate settings.").foregroundStyle(
                    .secondary
                )
            }
        }
    }

    private var simulator: some View {
        Group {
            heading(
                "Choose a simulator",
                "Redline reuses devices it manages. It leaves your personal Xcode simulators alone."
            )
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Model and runtime").font(.headline)
                    Spacer()
                    Button("Refresh") { loadCatalog() }.runButton().disabled(model.checkingCatalog)
                }
                if model.checkingCatalog {
                    ProgressView("Checking Xcode…")
                } else if model.profiles.isEmpty {
                    Text(model.error ?? "Install an iOS or watchOS runtime in Xcode, then refresh.").foregroundStyle(
                        .secondary
                    )
                } else {
                    SimulatorPicker(model: model)
                    Divider()
                    if let profile = model.profile {
                        let matching = model.ledger.devices.filter { $0.profile == profile }
                        if matching.isEmpty {
                            RunDetail(
                                "No matching Redline simulator",
                                "Creating a dedicated simulator uses disk space. After each run, Redline erases its apps and data."
                            )
                        } else {
                            RunDetail(
                                "Already managed by Redline",
                                "\(matching.count) matching · \(matching.filter { model.ledger.occupant($0.id) == nil }.count) unreserved. The next step checks availability in Xcode."
                            )
                        }
                    }
                }
            }.padding(.vertical, 18).runGroup()
            Text("This check uses one device. You can add more in Simulators, including a companion Watch.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var sessionChecks: some View {
        ForEach(Agent.allCases, id: \.rawValue) { agent in
            if model.sessionLog.links[agent.rawValue] != nil {
                let health = model.health(agent)
                Divider()
                result("\(agent.name) hooks", health.guidance(agent), passed: health.permitsSetup)
            }
        }
    }

    private var verified: Bool {
        guard let agents, checked != nil, model.permissionsReady, checkedLinks == model.sessionLog.links else {
            return false
        }
        return Self.accessReady(agents, selected: model.linkedAgents)
    }

    static func accessReady(_ rows: [HubWindowModel.AgentRow], selected: [Agent]) -> Bool {
        !selected.isEmpty
            && selected.allSatisfy { agent in
                rows.contains { $0.id == agent.rawValue && $0.health == .working }
            }
    }

    static func resultTitle(agents: [HubWindowModel.AgentRow]?, reserved: Bool) -> String {
        guard let agents else { return "Check your setup" }
        let ready = agents.filter { $0.health == .working }.map(\.name)
        guard reserved, !ready.isEmpty, ready.count == agents.count else { return "Setup needs attention" }
        return "Ready with " + ready.joined(separator: " and ")
    }

    @ViewBuilder private var verification: some View {
        heading(
            !model.permissionsReady
                ? "Setup needs attention" : Self.resultTitle(agents: agents, reserved: checked != nil),
            "Check local agent access and reserve one simulator briefly. This sends no message and does not build or erase anything."
        )
        VStack(spacing: 0) {
            if let agents {
                if agents.isEmpty {
                    result("Agent access", "Open Codex or install Claude Code, then check again.", passed: false)
                }
                ForEach(agents) { row in
                    result(
                        row.name,
                        [row.state, row.advice, row.command].compactMap { $0 }.joined(separator: " "),
                        passed: row.health == .working
                    )
                }
            } else {
                result("Agent access", "Check access for each connected agent.", passed: nil)
            }
            Divider()
            result(
                "Simulator reservation",
                checked.map { "\($0.profile.label) · Reserved and released" } ?? reservationError ?? model.profile?
                    .label ?? "Choose a simulator.",
                passed: checked != nil ? true : (reservationError != nil ? false : nil)
            )
            sessionChecks
        }.runGroup()
        if !model.permissionsReady {
            Button("Review agent permissions") {
                invalidateChecks()
                step = .workflow
            }.runButton()
        } else {
            Text("Redline checks report delivery separately in Connections.").foregroundStyle(.secondary)
        }
    }

    private func result(_ title: String, _ detail: String, passed: Bool?) -> some View {
        HStack(spacing: 14) {
            if let passed {
                Image(systemName: passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(passed ? Color.green : Color.orange)
                    .accessibilityLabel(passed ? "Passed" : "Needs attention")
            } else {
                Image(systemName: "circle").foregroundStyle(.secondary)
            }
            RunDetail(title, detail).textSelection(.enabled)
        }
    }

    private var needsDevice: Bool {
        !model.ledger.devices.contains { $0.profile == model.profile }
    }

    private var actionTitle: String {
        switch step {
        case .limits where limits != original: "Save and continue"
        case .simulator where needsDevice && model.profile != nil && !model.checkingCatalog: "Create simulator"
        case .verify where verified: "Open dashboard"
        case .verify: agents == nil ? "Run checks" : "Check again"
        default: "Continue"
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if step != .welcome {
                Button("Back") {
                    problem = nil
                    invalidateChecks()
                    if step == .simulator {
                        reviewLimits()
                    } else if let previous = Step(rawValue: step.rawValue - 1) {
                        step = previous
                    }
                }.runButton()
            }
            if let problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
            } else if step == .workflow && !model.permissionsReady {
                Text(
                    model.linkedAgents.isEmpty ? "Connect at least one agent." : "Finish the checks above to continue."
                )
                .foregroundStyle(.secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if step == .verify && verified {
                Button("Check again") { verify() }.runButton()
            }
            Button(actionTitle) { advance() }
                .runButton(primary: true)
                .disabled(step == .workflow && !model.permissionsReady)
                .disabled(step == .verify && model.checkingTrust)
                .disabled(step == .limits && limits == nil)
                .disabled(step == .simulator && (model.checkingCatalog || model.profile == nil))
        }.padding(.horizontal, 26).padding(.vertical, 17)
    }

    private func reviewLimits() {
        original = model.ledger.limits
        draft = RunLimitDraft(original)
        step = .limits
    }

    private func invalidateChecks() {
        checked = nil
        agents = nil
        checkedLinks = nil
        reservationError = nil
    }

    private func loadCatalog() {
        model.error = nil
        Task {
            await model.catalog()
            await model.refresh()
            guard step == .simulator && model.showingSetup else { return }
            model.profile = SimulatorProfile.preferred(in: model.profiles, managed: model.ledger.devices)
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { try await operation() } catch { problem = error.localizedDescription }
        }
    }

    private func leaveSetup(completed: Bool) {
        perform {
            if completed {
                guard verified, let checked, let checkedLinks else { return }
                do {
                    try await model.store.completeSetup(links: checkedLinks, device: checked)
                } catch {
                    invalidateChecks()
                    await model.checkConnections()
                    throw error
                }
            } else {
                try await model.store.pauseSetup()
            }
            await model.refresh()
            model.page = .runs
            model.showingSetup = false
        }
    }

    private func advance() {
        switch step {
        case .welcome:
            step = .workflow
            Task { await model.checkConnections() }
        case .workflow:
            guard model.permissionsReady else { return }
            perform {
                await model.checkConnections()
                guard model.permissionsReady else { return }
                try await model.store.pauseSetup()
                reviewLimits()
            }
        case .limits:
            guard let limits else { return }
            perform {
                if limits != original {
                    try await model.store.saveSetupLimits(limits, replacing: original)
                    await model.refresh()
                }
                step = .simulator
                loadCatalog()
            }
        case .simulator:
            guard let profile = model.profile else { return }
            if needsDevice {
                perform {
                    try await Self.create(profile, in: model.store)
                    await model.refresh()
                    step = .verify
                }
            } else {
                step = .verify
            }
        case .verify:
            if verified { leaveSetup(completed: true) } else { verify() }
        }
    }

    private func verify() {
        guard let profile = model.profile else { return }
        perform {
            invalidateChecks()
            await model.checkConnections()
            guard model.permissionsReady else { return }
            let links = model.sessionLog.links
            async let access = HubWindowModel.loadAgentRows(model.linkedAgents, sessionLinks: links)
            do { checked = try await model.store.checkReservation(profile) } catch {
                reservationError = error.localizedDescription
            }
            let rows = await access
            guard links == model.sessionLog.links else {
                invalidateChecks()
                throw RunProblem("The connections changed. Check again.")
            }
            checkedLinks = links
            agents = rows
        }
    }

    @concurrent private static func create(_ profile: SimulatorProfile, in store: RunStore) async throws {
        let ledger = try store.read()
        guard !ledger.devices.contains(where: { $0.profile == profile }) else { return }
        guard let free = store.freeGB(), free >= ledger.limits.minimumGB else {
            throw RunProblem("Check free space and the disk minimum before creating a simulator.")
        }
        _ = try RunXcode(store: store).create(profile)
    }
}
#endif
