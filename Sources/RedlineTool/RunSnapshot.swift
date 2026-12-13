#if os(macOS)
import AppKit
import SwiftUI

/// A snapshot belongs to one member of one run.
///
/// Refreshing a Watch never targets the phone.
struct RunSnapshot: View {
    let store: RunStore
    let run: SimulatorRun
    let member: UUID
    @State private var image: NSImage?
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        let profile = member == run.device ? run.request.profile : run.request.companion
        let height: CGFloat = run.deviceIDs.count == 2 ? 210 : 267
        VStack(spacing: 8) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxHeight: profile?.isWatch == true ? 140 : height)
                        .clipShape(.rect(cornerRadius: 14))
                        .accessibilityLabel(profile?.label ?? "Simulator snapshot")
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary).lineLimit(6).help(problem)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity).frame(height: height)
            VStack(spacing: 1) {
                Button {
                    Task { await snapshot() }
                } label: {
                    HStack(spacing: 6) {
                        Text(profile?.modelName ?? "Simulator").font(.subheadline.weight(.medium))
                        if loading { ProgressView().controlSize(.mini) } else { RunIcon.refresh }
                    }.frame(minHeight: 22).contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(loading)
                .accessibilityLabel("Refresh \(profile?.label ?? "simulator") snapshot")
                .help("Refresh \(profile?.label ?? "simulator") snapshot")
                if let profile { Text(profile.systemName).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .task(id: member) { await snapshot() }
    }

    private func snapshot() async {
        loading = true
        defer { loading = false }
        do {
            let data = try await Self.capture(store, run, member)
            guard let picture = NSImage(data: data) else { throw RunProblem("Cannot read this snapshot.") }
            image = picture
            problem = nil
        } catch {
            image = nil
            problem = error.localizedDescription
        }
    }

    @concurrent private static func capture(_ store: RunStore, _ run: SimulatorRun, _ member: UUID) async throws -> Data
    {
        try RunXcode(store: store).snapshot(run, member: member)
    }
}
#endif
