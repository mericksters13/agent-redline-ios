#if os(macOS)
import SwiftUI

struct RunDashboard: View {
    let model: RunModel
    let connections: HubWindowModel
    var motion = RunMotion()
    @State private var highlighted = Set<UUID>()

    var body: some View {
        Group {
            if !model.checkedWelcome {
                ProgressView("Opening Redline…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.showingSetup {
                GuidedSetup(model: model, hub: connections.hub)
            } else {
                dashboard
            }
        }
        .frame(minWidth: 1040, minHeight: 600)
        .tint(.primary)
        .task { await model.startDashboard() }
        .task(id: model.dashboardVisible && model.checkedWelcome) {
            if model.dashboardVisible && model.checkedWelcome { await model.observe() }
        }
        .task(id: model.page) {
            if model.dashboardVisible && (model.page == .connections || model.page == .cleanup) {
                await model.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard model.showingSetup || model.page == .connections else { return }
            Task { await model.checkConnections() }
        }
        .task(id: model.showingSetup) {
            if model.dashboardVisible && model.showingSetup { await model.refresh() }
        }
    }

    private var dashboard: some View {
        HStack(spacing: 0) {
            RunSidebar(model: model).labeledContentStyle(RunValueStyle())
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header
                    Divider()
                    if let error = model.error {
                        HStack {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                                .textSelection(.enabled).lineLimit(3).help(error)
                            Spacer()
                            Button("Dismiss") { model.error = nil }
                        }.padding()
                        Divider()
                    }
                    // Reset the entrance and local settings only when changing pages.
                    page
                        .modifier(RunPageEntrance())
                        .id(model.page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(.primary.opacity(model.page == .runs ? 0 : 0.018))
                        .disabled(model.busy)
                }
                if model.page == .runs, let run = model.selected {
                    Divider()
                    RunInspector(model: model, run: run, highlighted: highlighted.contains(run.id))
                        .labeledContentStyle(RunValueStyle())
                        .id(run.id)
                        .frame(width: 439)
                        .disabled(model.busy)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .runSurface(radius: 12)
        }
        .padding([.top, .bottom, .trailing], 8)
        .frame(minWidth: 1040, minHeight: 600)
        .background(.primary.opacity(0.04))
        .background(.background)
        .tint(.primary)
        .ignoresSafeArea(.container, edges: .top)
        // Track status across section moves and the change from a button to an unreserved row.
        .onChange(of: model.ledger) { previous, current in
            guard model.dashboardVisible else { return }
            let changes = model.page.changedStatuses(from: previous, to: current)
            if !changes.isEmpty { highlighted = changes }
        }
        .onChange(of: model.dashboardVisible ? model.page : nil) { highlighted.removeAll() }
        .task(id: highlighted) {
            guard !highlighted.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            highlighted.removeAll()
        }
        .task(id: model.dashboardVisible ? model.page : nil) {
            guard model.dashboardVisible, model.page == .connections || model.page == .reports else { return }
            await connections.observe(checkConnections: model.page == .connections)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.page {
        case .runs: RunList(model: model, highlighted: highlighted)
        case .simulators: RunSimulators(model: model, highlighted: highlighted)
        case .reports: ReportInbox(model: connections)
        case .connections: ConnectionsView(model: connections, runs: model)
        case .workflow: RunWorkflow(model: model)
        case .limits, .cleanup: RunSettings(model: model)
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            model.page.titleIcon.foregroundStyle(.secondary).accessibilityHidden(true)
            Text(model.page.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if model.busy { ProgressView().controlSize(.small) }
            if model.page == .reports {
                Button("Set up reports") { model.beginSetup(.report) }.runButton()
                Button(action: model.openInbox) {
                    Label {
                        Text("Open inbox")
                    } icon: {
                        RunIcon.folder
                    }
                }.runButton()
                    .help("Show the inbox in Finder")
            }
            if model.page == .runs {
                Button("Start a run") { model.beginSetup(.run) }.runButton()
                let used = model.ledger.simulatorCount
                let limit = model.ledger.limits.parallel
                HStack(spacing: 3) {
                    ForEach(0..<limit, id: \.self) { slot in
                        RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(slot < used ? 0.8 : 0.16))
                            .frame(width: 12, height: 5)
                            .animation(motion.change, value: slot < used)
                    }
                }
                .accessibilityHidden(true)
                Text("\(used) of \(limit) in use").font(.subheadline).foregroundStyle(.secondary)
                    .help("Each simulator uses one slot. Redline starts one build at a time.")
                if model.selected == nil {
                    Button {
                        model.page = .simulators
                    } label: {
                        Label {
                            Text("Simulators").fixedSize()
                        } icon: {
                            RunIcon.phoneSmall
                        }
                    }.runButton()
                }
            }
        }
        .runPanelBar(horizontalInset: 22)
    }
}
#endif
