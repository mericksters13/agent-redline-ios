#if os(macOS)
import SwiftUI

/// Show current usage separately from the outcome of earlier checks.
struct VerificationPanel: View {
    let model: RunModel
    @State private var expanded = true
    @State private var history = false

    var body: some View {
        let checks = model.ledger.verifications ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 10)
                        Text("Agent routing").font(.headline)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                Spacer()
                if checks.count > 3 {
                    Button("View all (\(checks.count))") { history = true }.buttonStyle(.link)
                }
            }
            if expanded {
                let limits = model.ledger.limits
                HStack(alignment: .top, spacing: 10) {
                    capacity("Simless builds", model.simlessCounts?.builds, "saved", limit: limits.simlessBuilds)
                    Divider().frame(height: 46)
                    capacity("Simless hosts", model.simlessCounts?.hosts, "running", limit: limits.simlessHosts)
                    Divider().frame(height: 46)
                    capacity("Simulators", model.ledger.simulatorCount, "in use", limit: limits.parallel)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                if checks.isEmpty {
                    Text("Redline will show where each check ran and why.")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(checks.prefix(3)) { check in
                            if check.id != checks.first?.id { Divider() }
                            row(check)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .sheet(isPresented: $history) {
            VStack(spacing: 0) {
                HStack {
                    Text("Recent agent checks").font(.headline)
                    Spacer()
                    Button("Done") { history = false }.keyboardShortcut(.cancelAction)
                }.padding()
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.ledger.verifications ?? []) { check in
                            row(check)
                            Divider()
                        }
                    }.padding(.horizontal)
                }
            }.frame(width: 620, height: 448)
        }
    }

    private func capacity(_ name: String, _ used: Int?, _ status: String, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.85)
            if let used {
                HStack(spacing: limit > 12 ? 1 : 3) {
                    ForEach(0..<limit, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(index < used ? Color.primary.opacity(0.8) : Color.primary.opacity(0.14))
                            .frame(height: 5)
                    }
                }.accessibilityHidden(true)
                Text(used > limit ? "\(used) \(status), limit \(limit)" : "\(used) of \(limit) \(status)")
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text("Usage unknown").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ check: VerificationActivity) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(
                systemName: check.destination == "Simless"
                    ? "cpu" : check.destination == "Simulator" ? "iphone" : "clock"
            )
            .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(check.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let destination = check.destination {
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(destination).fontWeight(.medium).fixedSize()
                    }
                }
                Text(check.reason).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 3) {
                Text(check.status).foregroundStyle(color(for: check.status))
                Text(.currentDate, format: RunAge(since: check.date)).foregroundStyle(.secondary)
            }.font(.subheadline.monospacedDigit()).fixedSize()
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .help("\(check.title) · \(check.date.formatted())\n\(check.reason)")
    }

    private func color(for status: String) -> Color {
        switch status {
        case "Passed": .green
        case "Waiting", "Timed out": .orange
        case "Running": .blue
        default: .red
        }
    }
}
#endif
