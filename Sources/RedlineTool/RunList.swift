#if os(macOS)
import SwiftUI

struct RunList: View {
    @Environment(\.colorScheme) private var scheme
    let model: RunModel
    let highlighted: Set<UUID>

    var body: some View {
        let ledger = model.ledger
        let selected = model.selected?.id
        VStack(spacing: 0) {
            if ledger.runs.isEmpty {
                ContentUnavailableView {
                    Label("No runs yet", systemImage: "square.stack.3d.up")
                } description: {
                    Text(
                        ledger.devices.isEmpty
                            ? "Check your simulators, then start a run from your agent."
                            : "Start a Redline run from your agent or Terminal. It will appear here."
                    )
                } actions: {
                    if ledger.devices.isEmpty {
                        Button("Set up an agent") { model.page = .workflow }.runButton(primary: true)
                    } else {
                        Button("View simulators") { model.page = .simulators }.runButton(primary: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            section(
                                "Active",
                                ledger.runs.filter { $0.phase.holdsDevice && $0.phase != .isolated },
                                selected
                            )
                            section("Waiting", ledger.runs.filter { $0.phase == .queued }, selected)
                            section("Needs attention", ledger.runs.filter { $0.phase == .isolated }, selected)
                            section(
                                "History",
                                ledger.runs.reversed().filter { !$0.phase.holdsDevice && $0.phase != .queued },
                                selected
                            )
                        }
                        .padding(.horizontal, 10).padding(.bottom, 16)
                    }
                    .onChange(of: selected, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
            Divider()
            Button {
                model.page = .workflow
            } label: {
                HStack(spacing: 8) {
                    RunIcon.terminalSmall.foregroundStyle(.secondary)
                    Text("Only runs started through Redline appear here.").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("Agent workflow").fontWeight(.medium).fixedSize()
                    RunIcon.chevron.foregroundStyle(.secondary)
                }.runPanelBar(horizontalInset: 22).contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    private func helpText(for run: SimulatorRun) -> String {
        let detail = run.reason ?? run.request.task
        guard let date = run.statusDate else { return detail }
        return "\(detail)\n\(run.phase.rawValue.capitalized) · \(date.formatted(date: .abbreviated, time: .standard))"
    }

    @ViewBuilder
    private func section(_ title: String, _ runs: [SimulatorRun], _ selected: UUID?) -> some View {
        if !runs.isEmpty {
            // A shared lazy stack can reuse the old status when a run moves between sections.
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.semibold)
                    Text(String(runs.count)).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.leading, 14).frame(height: 36).padding(.top, 10)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                ForEach(runs) { run in
                    let active = selected == run.id
                    let color = run.phase.color(for: scheme)
                    Button {
                        model.show(run)
                    } label: {
                        HStack(spacing: 12) {
                            run.phase.icon(small: false).foregroundStyle(color).frame(width: 20)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(run.request.task)
                                    .font(.system(size: 14, weight: active ? .semibold : .medium)).lineLimit(2)
                                Text(run.request.agent + "   ·   " + run.request.deviceNames)
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(run.phase.rawValue.capitalized).font(.subheadline.weight(.medium))
                                    .foregroundStyle(color)
                                    .statusHighlight(highlighted.contains(run.id))
                                if let date = run.statusDate {
                                    Text(.currentDate, format: RunAge(since: date))
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                        .accessibilityLabel(date.formatted(date: .abbreviated, time: .standard))
                                }
                            }
                            .fixedSize()
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 65)
                        .background(.primary.opacity(active ? 0.06 : 0), in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                    .help(helpText(for: run))
                }
            }
        }
    }
}

extension RunRequest {
    var deviceNames: String { profiles.map(\.modelName).joined(separator: " + ") }
}

extension SimulatorProfile {
    var modelName: String { type.replacingOccurrences(of: "-", with: " ") }
    var systemName: String {
        let family = isWatch ? "watchOS" : type.hasPrefix("iPad") ? "iPadOS" : "iOS"
        return family + " " + runtime.split(separator: "-").dropFirst().joined(separator: ".")
    }

    @MainActor func icon(small: Bool) -> Image {
        if isWatch { return small ? RunIcon.watchSmall : RunIcon.deviceWatch }
        if type.hasPrefix("iPad") { return small ? RunIcon.padDetail : RunIcon.devicePad }
        if type == "iPhone-Duo" { return Image(systemName: "rectangle.split.2x1") }
        return small ? RunIcon.phoneSmall : RunIcon.devicePhone
    }
}

extension SimulatorRun.Phase {
    @MainActor func icon(small: Bool) -> Image {
        switch self {
        case .running, .building: small ? RunIcon.runningSmall : RunIcon.activity
        case .queued: small ? RunIcon.clockSmall : RunIcon.clock
        case .isolated, .failed: small ? RunIcon.alertSmall : RunIcon.alert
        case .finished: small ? RunIcon.finishedSmall : RunIcon.finished
        case .resetting: RunIcon.refresh
        case .cancelled: Image(systemName: "xmark.circle")
        }
    }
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
