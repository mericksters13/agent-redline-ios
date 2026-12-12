#if os(macOS)
import SwiftUI

struct RunList: View {
    @Environment(\.colorScheme) private var scheme
    let model: RunModel

    var body: some View {
        let ledger = model.ledger
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                ForEach(0..<ledger.limits.parallel, id: \.self) { slot in
                    RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(slot < ledger.simulatorCount ? 1 : 0.16))
                        .frame(width: 15, height: 6)
                }
                Text("\(ledger.simulatorCount) of \(ledger.limits.parallel) simulators in use")
                Spacer()
                Text("One build at a time").lineLimit(2)
            }.foregroundStyle(.secondary)
            Divider()
            if ledger.runs.isEmpty {
                ContentUnavailableView {
                    Label("No runs yet", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Create a simulator, then start a run from your agent.")
                } actions: {
                    Button("Set up an agent") { model.page = .workflow }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        section("Active", runs: ledger.runs.filter { $0.phase.holdsDevice && $0.phase != .isolated })
                        section("Waiting", runs: ledger.runs.filter { $0.phase == .queued })
                        section("Needs attention", runs: ledger.runs.filter { $0.phase == .isolated })
                        // Refresh live rows when a request changes sections. Load older runs as they scroll into view.
                        LazyVStack(alignment: .leading, spacing: 8) {
                            section(
                                "History",
                                runs: ledger.runs.reversed().filter { !$0.phase.holdsDevice && $0.phase != .queued }
                            )
                        }
                    }
                }
            }
            Divider()
            Button {
                model.page = .workflow
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Only runs started through Redline").font(.headline)
                        Text("Xcode and other tools can still use this Mac.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }.contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private func section(_ title: String, runs: [SimulatorRun]) -> some View {
        if !runs.isEmpty {
            Text(title).font(.title3.bold()).padding(.top, 12).padding(.leading, 8)
            ForEach(runs) { run in
                let selected = model.selected?.id == run.id
                Button {
                    model.selection = run.id
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: run.request.profile.icon).font(.title2)
                            .frame(width: 44, height: 48).background(.background, in: .rect(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(run.request.task).font(.title3.bold()).lineLimit(2)
                            Text(run.request.profile.label)
                            if let other = run.request.companion { Text(other.label) }
                            Text("\(run.request.agent)  ·  \(run.request.scheme)").foregroundStyle(.secondary)
                            if let reason = run.reason {
                                Text(run.phase == .queued ? "Last check: \(reason)" : reason)
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(run.phase.rawValue.capitalized)
                            .foregroundStyle(run.phase.color(for: scheme)).font(.callout.weight(.medium))
                    }
                    .padding(15).background(.primary.opacity(selected ? 0.065 : 0), in: .rect(cornerRadius: 15))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

extension SimulatorRun.Phase {
    func color(for scheme: ColorScheme) -> Color {
        switch self {
        case .queued, .resetting: scheme == .dark ? .orange : Color(red: 0.60, green: 0.30, blue: 0)
        case .isolated, .failed: .red
        case .building, .running: scheme == .dark ? .green : Color(red: 0, green: 0.42, blue: 0.19)
        default: .secondary
        }
    }
}
#endif
