#if os(macOS)
import SwiftUI

struct RunDashboard: View {
    @State var model: RunModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(model.page.rawValue).font(.largeTitle.bold())
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    if model.page == .runs {
                        Button("Simulators", systemImage: "iphone") { model.page = .simulators }
                            .controlSize(.large)
                    }
                }
                if let error = model.error {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        Spacer()
                        Button("Dismiss") { model.error = nil }
                    }
                }
                Group {
                    switch model.page {
                    case .runs: RunList(model: model)
                    case .simulators: simulators
                    case .workflow: workflow
                    case .limits, .cleanup: RunSettings(model: model)
                    }
                }
                .disabled(model.busy)
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.background)
            if model.page == .runs, let run = model.selected {
                RunInspector(model: model, run: run)
                    .id(run.id)
                    .frame(width: run.request.companion == nil ? 340 : 438)
                    .disabled(model.busy)
            }
        }
        .frame(minWidth: 1020, minHeight: 570)
        .task { await model.observe() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Redline").font(.title2.bold())
                .padding(.horizontal, 10).padding(.vertical, 4)
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(.red, lineWidth: 1.5) }
                .overlay(alignment: .topTrailing) { Circle().fill(.red).frame(width: 8, height: 8).offset(x: 3, y: -3) }
                .padding(.leading, 8).padding(.bottom, 28)
            ForEach(RunModel.Page.allCases) { page in
                if page == .limits || page == .runs {
                    Text(page == .limits ? "This Mac" : "Workspace")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.leading, 9).padding(.top, 14)
                }
                Button {
                    model.page = page
                } label: {
                    Label(page.rawValue, systemImage: page.icon)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(.primary.opacity(model.page == page ? 0.09 : 0), in: .rect(cornerRadius: 9))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.page == page ? .isSelected : [])
                if page == .simulators {
                    Button("Reports", systemImage: "tray") { model.openInbox() }
                        .buttonStyle(.plain).padding(10)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                Label("This Mac", systemImage: "laptopcomputer").font(.headline)
                LabeledContent("CPU use", value: model.cpu.map { "\($0)%" } ?? "Sampling")
                LabeledContent("Free space", value: model.free.map { "\($0) GB" } ?? "Unknown")
                LabeledContent("Minimum", value: "\(model.ledger.limits.minimumGB) GB")
                if model.memoryWarning { Text("Memory pressure").foregroundStyle(.red) }
                Divider()
                Text("Local simulators").font(.subheadline).foregroundStyle(.secondary)
            }.padding(9)
        }
        .padding(.horizontal, 14).padding(.vertical, 25).frame(width: 198)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var simulators: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Redline only manages simulators you create here or with its command.")
                HStack {
                    Picker("Model and OS", selection: $model.profile) {
                        if model.profiles.isEmpty { Text("Checking Xcode…").tag(nil as SimulatorProfile?) }
                        ForEach(model.profiles, id: \.self) { profile in Text(profile.label).tag(Optional(profile)) }
                    }
                    Button("Create simulator") {
                        if let profile = model.profile { model.perform { _ = try RunXcode(store: $0).create(profile) } }
                    }
                    .disabled(model.profile == nil)
                }
                Text("Each simulator uses disk space. Finishing a run erases its apps and data.")
                    .foregroundStyle(.secondary)
                Divider()
                if model.ledger.devices.isEmpty {
                    ContentUnavailableView("No managed simulators", systemImage: "iphone")
                }
                ForEach(model.ledger.devices) { device in
                    let run = model.ledger.occupant(device.id)
                    HStack {
                        Label(device.profile.label, systemImage: device.profile.icon).font(.headline)
                        Spacer()
                        if let run {
                            Button(run.phase.rawValue.capitalized) {
                                model.selection = run.id
                                model.page = .runs
                            }
                        } else {
                            Text("Unreserved").foregroundStyle(.secondary)
                        }
                    }
                    Text(device.name).foregroundStyle(.secondary).textSelection(.enabled)
                    Divider()
                }
            }
        }.task { await model.catalog() }
    }

    private var workflow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Text("1. Create the simulators").font(.title2.bold())
                Text(
                    "Create each device under Simulators. For an iPhone and Watch, use a phone scheme that embeds the Watch app."
                )
                Text("2. Run the command from your agent").font(.title2.bold())
                Text("Use a new request ID for each job. Repeat the same request to check it or retry a queued job.")
                Text(SimulatorCommand.help).font(.body.monospaced()).textSelection(.enabled)
                    .padding(16).background(.quaternary, in: .rect(cornerRadius: 12))
                Text("3. Finish and reset").font(.title2.bold())
                Text(
                    "Finish the run here or with its run ID. Redline saves reports before it resets all reserved devices. End the session separately to clean registered temporary files."
                )
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension SimulatorProfile {
    var icon: String {
        if isWatch { return "applewatch" }
        if type.hasPrefix("iPad") { return "ipad" }
        return type == "iPhone-Duo" ? "rectangle.split.2x1" : "iphone"
    }
}
#endif
