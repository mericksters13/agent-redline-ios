#if os(macOS)
import SwiftUI

struct RunSimulators: View {
    @Bindable var model: RunModel
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Simulators on this Mac").font(.title.weight(.semibold))
                    Spacer()
                    Button {
                        creating = true
                    } label: {
                        Label {
                            Text("Create simulator")
                        } icon: {
                            RunIcon.plus
                        }
                    }.runButton(primary: true)
                }
                Text("Redline manages only the simulators it creates. Your personal devices stay separate.")
                    .foregroundStyle(.secondary).padding(.top, 7)
                HStack {
                    Text("Managed simulators").font(.headline)
                    Text(String(model.ledger.devices.count)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(model.ledger.simulatorCount) of \(model.ledger.limits.parallel) slots in use")
                        .foregroundStyle(.secondary)
                }.padding(.top, 32).padding(.bottom, 12)
                VStack(spacing: 0) {
                    if model.ledger.devices.isEmpty {
                        ContentUnavailableView("No managed simulators", systemImage: "iphone")
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(model.ledger.devices) { device in
                        if model.ledger.devices.first?.id != device.id { Divider() }
                        let run = model.ledger.occupant(device.id)
                        if let run {
                            Button {
                                model.show(run)
                            } label: {
                                deviceRow(device, run: run)
                            }.buttonStyle(.plain)
                        } else {
                            deviceRow(device, run: nil)
                        }
                    }
                }.runGroup()
                if let held = model.ledger.runs.first(where: { $0.phase == .isolated }) {
                    HStack {
                        RunIcon.alertInfo.foregroundStyle(.red)
                        Text("\(held.request.deviceNames) needs review before reuse.")
                        Spacer()
                        Button("Review run") { model.show(held) }.runButton()
                    }.padding(.top, 20)
                }
                Divider().padding(.vertical, 21)
                Text("Redline saves reports and drafts before erasing apps and data at the end of each run.")
                    .foregroundStyle(.secondary)
            }.runColumn()
        }
        .sheet(isPresented: $creating) { createSheet }
    }

    private func deviceRow(_ device: ManagedSimulator, run: SimulatorRun?) -> some View {
        let held = run?.phase == .isolated
        return HStack(spacing: 14) {
            device.profile.icon(small: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(device.profile.modelName).font(.system(size: 14, weight: .medium))
                Text(device.profile.systemName).font(.subheadline).foregroundStyle(.secondary)
            }.frame(width: 195, alignment: .leading)
            if let run { Text(run.request.task).lineLimit(2).foregroundStyle(.secondary) }
            Spacer()
            HStack(spacing: 6) {
                Circle().frame(width: 6, height: 6)
                Text(run?.phase.rawValue.capitalized ?? "Unreserved")
            }
            .fixedSize().font(.subheadline.weight(.medium))
            .foregroundStyle(held ? Color.red : run == nil ? .secondary : .primary)
            RunIcon.chevron.opacity(run == nil ? 0 : 1)
        }
        .frame(minHeight: 77).contentShape(.rect)
        .help(device.name)
        .contextMenu {
            Button("Copy simulator name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(device.name, forType: .string)
            }
        }
    }

    private var createSheet: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Create a dedicated simulator").font(.title2.bold())
            Text(
                "Choose an installed model and runtime. Each simulator uses disk space. Redline erases its apps and data after each run."
            )
            .fixedSize(horizontal: false, vertical: true)
            if model.checkingCatalog {
                ProgressView("Checking Xcode…")
            } else if model.profiles.isEmpty {
                Text(model.error ?? "No supported runtimes found. Check Xcode.").foregroundStyle(.secondary)
                Button("Check again") { Task { await model.catalog() } }
            } else {
                Picker("Model and runtime", selection: $model.profile) {
                    ForEach(model.profiles, id: \.self) { p in Text(p.label).tag(Optional(p)) }
                }.labelsHidden()
                if let profile = model.profile {
                    let count = model.ledger.devices.filter { $0.profile == profile }.count
                    if count > 0 {
                        Text(
                            count == 1
                                ? "Redline manages one matching simulator. Create another only for extra capacity."
                                : "Redline manages \(count) matching simulators. Create another only for extra capacity."
                        )
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { creating = false }.keyboardShortcut(.cancelAction)
                Button("Create simulator") {
                    guard let profile = model.profile else { return }
                    creating = false
                    model.perform { _ = try RunXcode(store: $0).create(profile) }
                }
                .disabled(model.profile == nil || model.checkingCatalog || model.busy)
                .runButton(primary: true)
            }
        }
        .frame(width: 384).padding(24)
        .task { await model.catalog() }
    }
}
#endif
