#if os(macOS)
import AppKit
import SwiftUI

/// Each new scan requires a new selection.
@MainActor @Observable
final class SessionFileReview {
    private(set) var session: SessionFiles
    private(set) var matching = [SessionFile]()
    private(set) var totals = [SessionLocation.Kind: Int64]()
    private(set) var selected = Set<String>()
    private(set) var selectedBytes: Int64 = 0
    var search = "" { didSet { filter() } }
    var kind: SessionLocation.Kind? { didSet { filter() } }
    var page = 0
    static let pageSize = 100

    init(_ session: SessionFiles) {
        self.session = session
        replace(with: session)
    }

    func replace(with session: SessionFiles) {
        self.session = session
        totals = session.files.reduce(into: [:]) { $0[$1.location.kind, default: 0] += $1.bytes }
        clear()
        kind = nil
        search = ""
    }

    private func filter() {
        page = 0
        if kind == nil && search.isEmpty {
            matching = session.files
            return
        }
        matching = session.files.filter {
            (kind == nil || $0.location.kind == kind)
                && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search))
        }
    }

    var rows: ArraySlice<SessionFile> {
        matching.dropFirst(page * Self.pageSize).prefix(Self.pageSize)
    }

    func choose(_ file: SessionFile, selected value: Bool) {
        guard !session.disconnected, file.protection == nil else { return }
        if value {
            if selected.insert(file.path).inserted { selectedBytes += file.bytes }
        } else if selected.remove(file.path) != nil {
            selectedBytes -= file.bytes
        }
    }

    var canSelectAll: Bool {
        !session.disconnected && matching.contains { $0.protection == nil && !selected.contains($0.path) }
    }

    func selectAll() {
        guard !session.disconnected else { return }
        var paths = selected
        var size = selectedBytes
        for file in matching where file.protection == nil && paths.insert(file.path).inserted {
            size += file.bytes
        }
        selected = paths
        selectedBytes = size
    }

    func clear() {
        selected = []
        selectedBytes = 0
    }
}

struct SessionFileSheet: View {
    let model: RunModel
    @Environment(\.dismiss) private var dismiss
    @State private var review: SessionFileReview
    @FocusState private var searching: Bool
    @State private var fetching = true
    @State private var removing = false
    @State private var pending: [SessionFile]?
    @State private var feedback: String?
    @State private var revision = 0

    init(model: RunModel, summary: SessionFiles) {
        self.model = model
        _review = State(initialValue: SessionFileReview(summary))
    }

    var body: some View {
        Group {
            if let pending {
                confirmation(pending)
            } else {
                picker
            }
        }
        .padding(24)
        .frame(width: 820, height: 580)
        .interactiveDismissDisabled(removing)
        .task(id: revision) { await reload() }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(review.session.title).font(.title2.weight(.semibold)).lineLimit(1)
                    Text(review.session.subtitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text("\(SessionFiles.count(review.session.fileCount)) · \(SessionFiles.size(review.session.bytes))")
                    .monospacedDigit().fontWeight(.medium)
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(fetching || removing).help("Scan again and clear the selection")
            }
            controls
            if fetching {
                ProgressView("Checking files…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if review.matching.isEmpty {
                ContentUnavailableView(
                    review.session.files.isEmpty ? "No files to review" : "No matching files",
                    systemImage: "folder",
                    description: Text(
                        review.session.files.isEmpty
                            ? "Refresh to check for new files in known session folders."
                            : "Try another location or search term."
                    )
                )
            } else {
                fileList
                pagination
            }
            if let feedback {
                Text(feedback).fontWeight(.medium).textSelection(.enabled)
            }
            if review.session.disconnected {
                Label("This agent disconnected. You can only view these files.", systemImage: "info.circle")
            }
            if review.session.incomplete {
                Label(
                    "Some files could not be tracked or read. The total may be incomplete.",
                    systemImage: "info.circle"
                )
            }
            Divider()
            if review.session.active {
                Label(
                    "This session is open. Deleting files can break the ongoing task.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange).fontWeight(.medium)
            }
            footer
        }
    }

    private func confirmation(_ files: [SessionFile]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                "Permanently delete \(SessionFiles.count(files.count)) (\(SessionFiles.size(review.selectedBytes)))?",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.red).font(.title2.weight(.semibold))
            Text(review.session.title).font(.headline).lineLimit(1)
            Text(
                review.session.active
                    ? "This session is still open. Deleting files can break the ongoing task. You cannot undo this."
                    : "Another task may still need these files. You cannot undo this."
            )
            .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files) { file in
                        HStack(spacing: 12) {
                            Text(file.path).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Text(SessionFiles.size(file.bytes)).monospacedDigit().fixedSize()
                        }.padding(.vertical, 10)
                        Divider()
                    }
                }.padding(.horizontal, 12)
            }.runSurface()
            HStack {
                Button("Delete permanently", role: .destructive) {
                    pending = nil
                    remove(files)
                }.runButton()
                Spacer()
                Button("Cancel", role: .cancel) { pending = nil }
                    .keyboardShortcut(.defaultAction).runButton(primary: true)
            }
        }
    }

    private var controls: some View {
        @Bindable var review = review
        return HStack(spacing: 12) {
            let filtered = review.kind != nil || !review.search.isEmpty
            Button(filtered ? "Select All Results" : "Select All", systemImage: "checkmark.square") {
                review.selectAll()
            }
            .keyboardShortcut(searching ? nil : KeyboardShortcut("a", modifiers: .command))
            .disabled(!review.canSelectAll)
            .help("Select all removable files on every page of the current results")
            Button("Deselect All") { review.clear() }
                .disabled(review.selected.isEmpty)
                .help("Clear the entire selection, including files hidden by filters")
            Picker("Location", selection: $review.kind) {
                Text("All locations").tag(nil as SessionLocation.Kind?)
                ForEach(SessionLocation.Kind.allCases, id: \.self) { kind in
                    if let bytes = review.totals[kind] {
                        Text("\(kind.rawValue) · \(SessionFiles.size(bytes))").tag(Optional(kind))
                    }
                }
            }.labelsHidden().frame(width: 205)
            TextField("Search file names and paths", text: $review.search)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
        }.disabled(fetching || removing)
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(review.rows) { file in
                    SessionFileRow(file: file, selected: review.selected.contains(file.path)) {
                        review.choose(file, selected: $0)
                    }
                    .disabled(review.session.disconnected)
                    Divider()
                }
            }.padding(.horizontal, 12)
        }
        .id(review.rows.first?.id)
        .runSurface()
        .disabled(removing)
    }

    private var pagination: some View {
        HStack {
            let start = review.page * SessionFileReview.pageSize
            Text("\(start + 1)–\(start + review.rows.count) of \(SessionFiles.count(review.matching.count))")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if review.matching.count > SessionFileReview.pageSize {
                Button("Previous") { review.page -= 1 }.disabled(review.page == 0)
                Button("Next") { review.page += 1 }.disabled(start + review.rows.count == review.matching.count)
            }
        }
    }

    private var footer: some View {
        HStack {
            if removing {
                ProgressView().controlSize(.small)
                Text("Checking and deleting files…")
            } else {
                Text(
                    "\(SessionFiles.count(review.selected.count)) selected · \(SessionFiles.size(review.selectedBytes))"
                )
                .monospacedDigit()
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Delete", role: .destructive) {
                pending = review.session.files.filter { review.selected.contains($0.path) }
            }.runButton()
                .disabled(review.selected.isEmpty || fetching)
        }.disabled(removing)
    }

    private func reload() async {
        fetching = true
        if !removing { feedback = nil }
        defer { fetching = false }
        do {
            let files = try await Self.load(model.store, id: review.session.id)
            try Task.checkCancellation()
            review.replace(with: files)
        } catch {
            if Task.isCancelled { return }
            review.clear()
            feedback = error.localizedDescription
        }
    }

    private func remove(_ selected: [SessionFile]) {
        guard !selected.isEmpty, !removing else { return }
        removing = true
        Task {
            defer { removing = false }
            do {
                let count = try await Self.delete(model.store, id: review.session.id, files: selected)
                let skipped = selected.count - count
                feedback = "Deleted \(SessionFiles.count(count))."
                if skipped > 0 {
                    feedback =
                        "Deleted \(SessionFiles.count(count)). Skipped \(skipped) that changed, disappeared or were in use."
                }
            } catch {
                feedback = error.localizedDescription
            }
            await reload()
            await model.refresh(afterCleanup: true)
        }
    }

    @concurrent private static func load(_ store: RunStore, id: UUID) async throws -> SessionFiles {
        guard let files = try store.filesBySession(only: id).first else {
            throw RunProblem("This session is no longer available. Close the review and refresh Cleanup.")
        }
        return files
    }

    @concurrent private static func delete(_ store: RunStore, id: UUID, files: [SessionFile]) async throws -> Int {
        try store.removeSelected(files, session: id)
    }
}

private struct SessionFileRow: View {
    let file: SessionFile
    let selected: Bool
    let choose: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        let url = URL(filePath: file.path)
        HStack(spacing: 12) {
            Toggle(url.lastPathComponent, isOn: Binding(get: { selected }, set: choose))
                .toggleStyle(.checkbox).labelsHidden().disabled(file.protection != nil)
                .accessibilityLabel("Select \(url.lastPathComponent)")
            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
                    .font(.callout).foregroundStyle(.secondary)
            }.textSelection(.enabled).help(file.path)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(SessionFiles.size(file.bytes)).monospacedDigit()
                Text(file.protection ?? file.location.kind.rawValue).font(.callout).foregroundStyle(.secondary)
            }.fixedSize()
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
                .accessibilityLabel("Show \(url.lastPathComponent) in Finder")
        }.padding(.vertical, 9)
    }
}
#endif
