#if os(macOS)
import SwiftUI

extension SessionFiles {
    static func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 bytes" : bytes.formatted(.byteCount(style: .file))
    }

    static func count(_ files: Int) -> String {
        files == 1 ? "1 file" : "\(files.formatted()) files"
    }
}

struct SessionFilesSection: View {
    let model: RunModel
    @State private var summaries: [SessionFiles] = []
    @State private var review: SessionFiles?
    @State private var expanded = false
    @State private var loading = true
    @State private var failure: String?
    @State private var revision = 0

    var body: some View {
        HStack {
            Text("Files by session").font(.headline)
            Spacer()
            if loading { ProgressView().controlSize(.small) }
            Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                .buttonStyle(.borderless).disabled(loading)
        }.padding(.bottom, 10)
        VStack(spacing: 0) {
            if let failure {
                Text(failure).foregroundStyle(.red).padding(.vertical, 20)
            } else if summaries.isEmpty {
                Text(loading ? "Checking session folders…" : "No sessions to review yet.")
                    .foregroundStyle(.secondary).padding(.vertical, 20)
            } else {
                ForEach(summaries.prefix(expanded ? summaries.count : 4)) { item in
                    if summaries.first?.id != item.id { Divider() }
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).fontWeight(.medium).lineLimit(1).help(item.title)
                            Text(item.subtitle).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(SessionFiles.size(item.bytes)).fontWeight(.medium).monospacedDigit()
                            Text(item.incomplete ? "Partial scan" : SessionFiles.count(item.fileCount))
                                .foregroundStyle(.secondary)
                        }.fixedSize()
                        Button("Review files") { review = item }.runButton()
                            .accessibilityLabel("Review files for \(item.title)")
                    }.padding(.vertical, 14)
                }
                if summaries.count > 4 {
                    Divider()
                    Button(expanded ? "Show fewer sessions" : "Show all \(summaries.count) sessions") {
                        expanded.toggle()
                    }.buttonStyle(.borderless).padding(.vertical, 12)
                }
            }
        }.frame(maxWidth: .infinity).runGroup()
            .task(id: model.dashboardVisible && review == nil ? revision : nil) {
                guard model.dashboardVisible, review == nil else { return }
                while !Task.isCancelled {
                    loading = true
                    do {
                        let results = try await Self.load(model.store)
                        try Task.checkCancellation()
                        summaries = results
                        failure = nil
                    } catch {
                        if Task.isCancelled { return }
                        failure = error.localizedDescription
                    }
                    loading = false
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
            .onChange(of: model.lastCleanupCount) { revision += 1 }
            .sheet(item: $review) { item in
                SessionFileSheet(model: model, summary: item)
            }
        Text("Sizes cover known session folders and files reported by tools. Other files can be missing.")
            .font(.callout).foregroundStyle(.secondary).padding(.top, 10)
    }

    @concurrent private static func load(_ store: RunStore) async throws -> [SessionFiles] {
        try store.filesBySession(summariesOnly: true)
    }
}
#endif
