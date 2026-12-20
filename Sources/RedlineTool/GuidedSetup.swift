#if os(macOS)
import AppKit
import SwiftUI

/// Local runs, report delivery and automatic tracking have independent requirements.
struct GuidedSetup: View {
    let model: RunModel
    let hub: Hub
    @State private var projects: [SetupProject] = []
    @State private var selected: SetupProject?
    @State private var loading = false
    @State private var agents: [HubWindowModel.AgentRow]?
    @State private var checking = false
    @State private var cleanup = false

    private var goal: SetupIntent.Goal { model.setupIntent.goal }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                RedlineWordmark().padding(.leading, 9).padding(.top, 39).padding(.bottom, 30)
                ForEach(SetupIntent.Goal.allCases, id: \.self) { item in
                    if item == .track || item == .report { Divider().padding(.vertical, 8) }
                    Button {
                        guard item != goal else { return }
                        model.error = nil
                        model.setupIntent.goal = item
                        save()
                    } label: {
                        HStack {
                            Image(systemName: icon(item)).frame(width: 22)
                            Text(item.title).fontWeight(item == goal ? .semibold : .regular)
                            Spacer()
                        }
                        .padding(.horizontal, 10).frame(height: 38)
                        .background(.primary.opacity(item == goal ? 0.075 : 0), in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(item == goal ? .isSelected : [])
                }
                Spacer()
                Text("On this Mac").foregroundStyle(.secondary).padding(10)
            }.padding(.horizontal, 15).frame(width: 238)
            VStack(spacing: 0) {
                HStack {
                    Text("Quick setup").font(.headline)
                    Spacer()
                    Button("Finish later") { leave(.runs, pause: true) }.runButton()
                }.padding(.horizontal, 26).frame(height: 66)
                Divider()
                GeometryReader { space in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(goal == .demo ? "Welcome to Redline" : goal.title)
                                .font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            if goal.usesProject { projectPicker }
                            if goal == .track {
                                tracking
                            } else if goal == .clean {
                                fileCleanup
                            } else if goal == .demo || selected != nil {
                                if goal.reports, let selected {
                                    SetupReport(model: model, hub: hub, app: selected, phone: goal == .phone)
                                        .id(selected.id)
                                } else {
                                    SetupLaunch(model: model, app: goal == .demo ? nil : selected, pair: goal == .pair)
                                    { run in
                                        model.show(run)
                                        leave(.runs)
                                    }
                                    .id(goal == .demo ? "demo" : selected?.id)
                                }
                            }
                            if let error = model.error {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.red).textSelection(.enabled).fixedSize(
                                        horizontal: false,
                                        vertical: true
                                    )
                            }
                        }
                        .frame(maxWidth: 660, alignment: .leading)
                        .padding(.vertical, 28).padding(.horizontal, 30)
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                    }.id(goal)
                }
            }.runSurface(radius: 12)
        }
        .padding([.vertical, .trailing], 8)
        .background(.primary.opacity(0.04)).background(.background)
        .ignoresSafeArea(.container, edges: .top)
        .disabled(model.busy || loading)
        .task(id: goal) {
            cleanup = model.ledger.limits.cleanLowDisk
            if goal.usesProject, let folder = model.setupIntent.project, selected == nil, projects.isEmpty {
                await load(URL(filePath: folder))
            }
        }
    }

    private func icon(_ goal: SetupIntent.Goal) -> String {
        switch goal {
        case .demo: "play.circle"
        case .run: "iphone"
        case .pair: "rectangle.on.rectangle"
        case .report: "bubble.left"
        case .phone: "cable.connector"
        case .track: "terminal"
        case .clean: "internaldrive"
        }
    }

    @ViewBuilder private var projectPicker: some View {
        if loading {
            ProgressView("Checking the project…")
        } else {
            HStack {
                if let selected {
                    RunDetail(selected.name, selected.project.lastPathComponent + " · " + selected.scheme)
                } else {
                    RunDetail("Choose your app", "Drop a project, workspace or project folder here.")
                }
                Spacer()
                Button(selected == nil ? "Choose project…" : "Change…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Choose"
                    if panel.runModal() == .OK, let url = panel.url { Task { await load(url) } }
                }.runButton(primary: selected == nil)
            }.runGroup()
                .dropDestination(for: URL.self) { urls, _ in
                    guard !model.busy, !loading, urls.count == 1, let url = urls.first, url.isFileURL else {
                        return false
                    }
                    Task { await load(url) }
                    return true
                }
            if projects.count > 1 {
                Picker("App", selection: Binding(get: { selected }, set: { choose($0) })) {
                    Text("Choose an app").tag(nil as SetupProject?)
                    ForEach(projects) { app in
                        Text("\(app.name) · \(app.project.lastPathComponent) · \(app.scheme)").tag(Optional(app))
                    }
                }
            }
        }
    }

    private func load(_ folder: URL) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        model.error = nil
        do {
            let apps = try await Self.inspect(folder)
            projects = apps
            let remembered = apps.filter {
                $0.project.path == model.setupIntent.project && $0.scheme == model.setupIntent.scheme
            }
            model.setupIntent.project = folder.path
            choose(apps.count == 1 ? apps[0] : (remembered.count == 1 ? remembered[0] : nil))
        } catch {
            projects = []
            selected = nil
            model.setupIntent.project = nil
            model.setupIntent.scheme = nil
            model.error = error.localizedDescription
        }
    }

    @concurrent private static func inspect(_ url: URL) async throws -> [SetupProject] {
        try SetupProject.discover(in: url)
    }

    private func choose(_ project: SetupProject?) {
        selected = project
        if let project { model.setupIntent.project = project.project.path }
        model.setupIntent.scheme = project?.scheme
        model.error = nil
        save()
    }

    private func save() {
        do { try model.store.saveIntent(model.setupIntent) } catch { model.error = error.localizedDescription }
    }

    private func leave(_ page: RunModel.Page, pause: Bool = false) {
        do {
            try model.store.saveIntent(pause ? model.setupIntent : nil)
            model.ledger = try model.store.read()
            model.page = page
            model.showingSetup = false
        } catch { model.error = error.localizedDescription }
    }

    @ViewBuilder private var fileCleanup: some View {
        Text(
            "Finishing a run saves drafts and reports, then erases only the reserved simulators. Removing builds is optional."
        )
        .font(.system(size: 15)).foregroundStyle(.secondary)
        Toggle(isOn: $cleanup) {
            RunDetail(
                "Clean up below \(model.ledger.limits.minimumGB) GB free",
                "Remove the oldest eligible builds after a successful reset. Keep pinned and changed builds."
            )
        }.toggleStyle(.switch).runGroup()
        if cleanup && !model.ledger.limits.cleanLowDisk && model.belowMinimum {
            Text("Space is already low. Saving this setting can remove eligible builds now.").foregroundStyle(.orange)
        }
        HStack {
            Button("Review files") { leave(.cleanup, pause: true) }.runButton()
            Spacer()
            Button(cleanup == model.ledger.limits.cleanLowDisk ? "Open dashboard" : "Save settings") {
                var limits = model.ledger.limits
                if limits.cleanLowDisk == cleanup {
                    leave(.runs)
                } else {
                    limits.cleanLowDisk = cleanup
                    model.update(limits) { leave(.cleanup) }
                }
            }.runButton(primary: true)
        }
    }

    @ViewBuilder private var tracking: some View {
        Text(
            "Connect only the agents that should manage simulator starts and track session files. You can run apps without tracking."
        )
        .foregroundStyle(.secondary)
        SessionConnections(model: model)
        if checking { ProgressView("Checking agent access…") }
        if let agents {
            ForEach(agents) { row in
                RunDetail(row.name, [row.state, row.advice].compactMap { $0 }.joined(separator: " "))
            }
            if !agents.isEmpty && Self.accessReady(agents, selected: agents.compactMap { Agent(rawValue: $0.id) }) {
                Button("Open connections") { leave(.connections) }.runButton(primary: true)
            }
        }
        Color.clear.frame(height: 1).task(id: model.linkedAgents.filter { model.health($0).permitsSetup }) {
            agents = nil
            let ready = model.linkedAgents.filter { model.health($0).permitsSetup }
            guard !ready.isEmpty else {
                checking = false
                return
            }
            checking = true
            let rows = await HubWindowModel.loadAgentRows(ready, sessionLinks: model.sessionLog.links)
            guard !Task.isCancelled else { return }
            checking = false
            agents = rows
        }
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
}
#endif
