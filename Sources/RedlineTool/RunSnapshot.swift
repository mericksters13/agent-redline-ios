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
        .task(id: member) {
            if run.request.isSetup, let started = run.phaseStartedAt {
                let delay = 2 - Date.now.timeIntervalSince1970 + started
                if delay > 0 { try? await Task.sleep(for: .seconds(min(delay, 2))) }
            }
            if !Task.isCancelled { await snapshot(waitForLaunch: run.request.isSetup) }
        }
    }

    private func snapshot(waitForLaunch: Bool = false) async {
        loading = true
        defer { loading = false }
        do {
            let data = try await Self.capture(store, run, member, retry: waitForLaunch)
            guard let picture = NSImage(data: data) else { throw RunProblem("Cannot read this snapshot.") }
            image = picture
            problem = nil
        } catch {
            image = nil
            problem = error.localizedDescription
        }
    }

    @concurrent private static func capture(_ store: RunStore, _ run: SimulatorRun, _ member: UUID, retry: Bool)
        async throws -> Data
    {
        let xcode = RunXcode(store: store)
        var image = try xcode.snapshot(run, member: member)
        if retry {
            for _ in 0..<8 {
                guard isBlank(image) else { break }
                try await Task.sleep(for: .seconds(2))
                image = try xcode.snapshot(run, member: member)
            }
        }
        return image
    }

    /// A new simulator can report a successful launch while the screen is still black.
    nonisolated static func isBlank(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let context = CGContext(
                data: nil,
                width: 32,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 32,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ),
            let pixels = context.data
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        let values = UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: 32 * 32)
        return (values.max() ?? 0) - (values.min() ?? 0) <= 2
    }
}
#endif
