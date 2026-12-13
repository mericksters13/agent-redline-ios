#if os(macOS)
import SwiftUI

struct RedlineWordmark: View {
    var body: some View {
        Text("Redline")
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(.red, lineWidth: 1.4) }
            .overlay(alignment: .topTrailing) { Circle().fill(.red).frame(width: 7, height: 7).offset(x: 2, y: -2) }
    }
}

struct RunSidebar: View {
    let model: RunModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            RedlineWordmark()
                .padding(.leading, 10).padding(.top, 40).padding(.bottom, 15)
            section("Workspace")
            item(.runs)
            item(.simulators)
            item(.reports)
            item(.connections)
            item(.workflow)
            section("Settings").padding(.top, 12)
            item(.limits)
            item(.cleanup)
            Spacer(minLength: 8)
            readings
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .padding(.horizontal, 13).frame(width: 216)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 11).frame(minHeight: 29).accessibilityAddTraits(.isHeader)
    }

    private func item(_ page: RunModel.Page) -> some View {
        let selected = model.page == page
        return Button {
            model.page = page
        } label: {
            HStack(spacing: 10) {
                page.icon.foregroundStyle(.primary.opacity(selected ? 1 : 0.68))
                Text(page.rawValue).fontWeight(selected ? .semibold : .regular)
                Spacer()
                if page == .runs {
                    Text(String(model.ledger.activeCount)).font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityLabel("\(model.ledger.activeCount) active runs")
                }
            }
            .padding(.horizontal, 11).frame(minHeight: 34)
            .background(.primary.opacity(selected ? 0.07 : 0), in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("This Mac")
            } icon: {
                RunIcon.monitor
            }.font(.body.weight(.medium))
            LabeledContent("CPU use", value: model.cpu.map { "\($0)%" } ?? "Sampling")
            LabeledContent("Free space", value: model.free.map { "\($0) GB" } ?? "Unknown")
                .foregroundStyle(model.belowMinimum ? Color.orange : .primary)
            LabeledContent("Minimum", value: "\(model.ledger.limits.minimumGB) GB")
            if model.memoryWarning { Text("Memory pressure").foregroundStyle(.red) }
            Divider()
            HStack {
                Circle().fill(.secondary).frame(width: 6, height: 6)
                Text("Local simulators")
            }.foregroundStyle(.secondary)
        }
        .monospacedDigit().font(.subheadline)
        .padding(.horizontal, 10).padding(.bottom, 16)
    }
}
#endif
