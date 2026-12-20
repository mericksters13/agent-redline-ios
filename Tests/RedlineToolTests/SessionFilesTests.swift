#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import RedlineTool

struct SessionFilesTests {
    private let home = TemporaryFolder("FileReview")
    private let connection = SessionLink(executable: "/usr/bin/true")
    private var store: RunStore { RunStore(HubPaths(root: home.url.appending(path: "Redline"))) }
    private let fm = FileManager.default

    private func start(agent: Agent = .codex) throws -> AgentSession {
        let session = AgentSession(link: connection.id, agent: agent.rawValue, key: UUID().uuidString, project: "Demo")
        try store.changeSessions { log, _ in
            log.links[agent.rawValue] = connection
            log.sessions.append(session)
        }
        return session
    }

    @discardableResult
    private func create(_ url: URL, _ bytes: Int = 6000) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 12, count: bytes).write(to: url)
        return url
    }

    private func inventory(_ session: AgentSession) throws -> SessionFiles {
        try #require(store.filesBySession(home: home.url, only: session.id).first)
    }

    private func remove(_ files: [SessionFile], _ session: AgentSession) throws -> Int {
        try store.removeSelected(files, session: session.id, home: home.url)
    }

    private func export(_ session: AgentSession) -> URL {
        home.url.appending(path: ".codex/visualizations/2026/01/03").appending(component: session.key)
    }

    @Test func exportCopiesBelongOnlyToTheMatchingOpenSession() throws {
        let a = try start()
        let b = try start()
        let selected = try create(export(a).appending(path: "first/Images/sample.png"))
        let retained = try create(export(a).appending(path: "second/Images/sample.png"))
        let other = try create(export(b).appending(path: "first/Images/sample.png"))
        let shown = try inventory(a)
        #expect(shown.active)
        #expect(shown.files.count == 2)
        #expect(shown.bytes == shown.files.reduce(Int64(0)) { $0 + $1.bytes })
        #expect(shown.bytes > 0)
        let chosen = shown.files.filter { $0.path.contains("/first/") }
        try #require(chosen.count == 1)
        #expect(try remove(chosen, b) == 0)
        #expect(try remove(chosen, a) == 1)
        #expect(!fm.fileExists(atPath: selected.path))
        #expect(fm.fileExists(atPath: retained.path))
        #expect(fm.fileExists(atPath: other.path))
        #expect(try inventory(a).bytes == shown.bytes - chosen[0].bytes)
        #expect(try inventory(a).active)
    }

    @Test func localReaderCheckSurvivesClosedDescriptors() throws {
        let file = try create(home.url.appending(component: "busy"))
        let stamp = try FileStamp(file)
        let earlier = try FileHandle(forReadingFrom: file)
        let reader = try FileHandle(forReadingFrom: file)
        try earlier.close()
        #expect(!stamp.isClosedHere())
        try reader.close()
        #expect(stamp.isClosedHere())
    }

    @Test func protectedAndChangedFilesSurvive() throws {
        let session = try start()
        let folder = export(session)
        let changed = try create(folder.appending(component: "changed"))
        let replaced = try create(folder.appending(component: "replaced"))
        let busy = try create(folder.appending(component: "busy"))
        let external = try create(home.url.appending(path: "elsewhere/secret"))
        try fm.createSymbolicLink(
            at: folder.appending(component: "outside"),
            withDestinationURL: external.deletingLastPathComponent()
        )
        try fm.linkItem(at: external, to: folder.appending(component: "linked"))
        let report = try create(folder.appending(path: "protected/report.json"))
        let repo = try create(folder.appending(path: "repo/source"))
        try create(folder.appending(path: "repo/.git/head"))
        let files = try inventory(session).files
        #expect(files.count == 5)
        #expect(files.filter { $0.protection != nil }.count == 2)
        let handle = try FileHandle(forReadingFrom: busy)
        defer { try? handle.close() }
        try Data([1, 2]).write(to: changed)
        try Data([2]).write(to: replaced, options: .atomic)
        #expect(try remove(files, session) == 0)
        for url in [changed, replaced, busy, external, report, repo] { #expect(fm.fileExists(atPath: url.path)) }
    }

    @Test func simulatorFilesFollowTheReservationAndBundle() throws {
        let session = try start()
        let profile = SimulatorProfile(type: "iPhone-17", runtime: "iOS-26-0")
        let device = ManagedSimulator(id: UUID(), name: "Demo", profile: profile)
        let request = RunRequest(
            key: "demo",
            session: "test",
            agent: "Codex",
            task: "Check screens",
            project: "Example",
            scheme: "Example",
            profile: profile
        )
        let run = SimulatorRun(
            request: request,
            phase: .running,
            device: device.id,
            bundle: "org.example.demo",
            trackingSession: session.id
        )
        try store.change {
            $0.devices.append(device)
            $0.runs.append(run)
        }
        let apps = home.url.appending(path: "Library/Developer/CoreSimulator/Devices")
            .appending(component: device.id.uuidString).appending(path: "data/Containers/Data/Application")
        let firstApp = apps.appending(component: UUID().uuidString)
        let previous = try create(firstApp.appending(path: "Documents/previous.txt"))
        try store.prepare(run.id)
        for name in ["org.example.demo", "org.example.unrelated", "com.apple.system"] {
            let app = name == run.bundle ? firstApp : apps.appending(component: UUID().uuidString)
            let file = app.appending(component: ".com.apple.mobile_container_manager.metadata.plist")
            try create(app.appending(path: "Documents/Capture/shot.png"))
            try PropertyListEncoder().encode(["MCMMetadataIdentifier": name]).write(to: file)
        }
        try create(store.build(run.id).appending(path: "Build/Product"))
        try create(store.build(run.id).appending(path: "SourcePackages/checkouts/lib/Package.swift"))
        let first = try inventory(session)
        #expect(first.files.count == 3)
        #expect(first.files.filter { $0.protection == nil }.count == 1)
        try store.change {
            $0.runs[0].sessionBoot = true
            $0.runs[0].bootedAt = Date.now.timeIntervalSince1970
            $0.runs[0].bundle = nil
        }
        let fresh = try create(firstApp.appending(path: "Documents/After boot/shot.png"))
        let exported = try create(export(session).appending(path: "Images/shot.png"))
        let booted = try inventory(session)
        #expect(
            booted.files.filter { $0.location.kind == .simulator }.map(\.path) == [FileStamp.physicalPath(fresh.path)]
        )
        #expect(try remove(first.files, session) == 0)
        #expect(try remove(booted.files.filter { $0.location.kind == .simulator }, session) == 1)
        #expect(fm.fileExists(atPath: previous.path))
        #expect(fm.fileExists(atPath: exported.path))
        #expect(try remove(booted.files.filter { $0.location.kind == .exports }, session) == 1)
        #expect(try inventory(session).files.count == 2)
        #expect(try store.read().runs.first?.phase == .running)
        try store.change {
            $0.runs[0].phase = .finished
            $0.runs[0].released = .now
        }
        let released = try inventory(session)
        #expect(try remove(first.files, session) == 0)
        #expect(try remove(released.files, session) == 1)
        #expect(try inventory(session).files.count == 1)
        let build = store.build(run.id)
        try store.change { $0.runs[0].build = try FileStamp.output(build) }
        try fm.moveItem(at: build, to: home.url.appending(component: "original-build"))
        let replacement = try create(build.appending(path: "New/Product"))
        let unexpected = try inventory(session)
        #expect(unexpected.files.isEmpty)
        #expect(try remove(unexpected.files, session) == 0)
        #expect(fm.fileExists(atPath: replacement.path))

        // A package checkout can prevent Redline from saving a whole build fingerprint.
        try store.change {
            $0.runs[0].build = nil
            $0.runs[0].released = Date.now.addingTimeInterval(-60)
        }
        #expect(try inventory(session).files.isEmpty)
        #expect(fm.fileExists(atPath: replacement.path))
    }

    @Test func changingTheConnectionInvalidatesAnOpenReview() throws {
        let a = try start()
        let other = try start()
        let file = try create(store.sessionFolder(a).appending(component: "note"))
        let selected = try inventory(a).files
        try store.changeSessions { log, _ in log.links[a.agent] = SessionLink(executable: "/bin/false") }
        #expect(try remove(selected, a) == 0)
        #expect(try remove(selected, other) == 0)
        #expect(fm.fileExists(atPath: file.path))
    }

    @Test(arguments: Agent.allCases) func matchedHooksSeparateNewOutputsFromEdits(_ agent: Agent) throws {
        let session = try start(agent: agent)
        let old = try create(home.url.appending(component: "existing"))
        for name in ["existing", "created", "nested"] {
            var event = SessionEvent(
                sessionID: session.key,
                hookEventName: "PreToolUse",
                cwd: home.url.path,
                toolName: "Write",
                toolUseID: name,
                toolInput: .init(filePath: name)
            )
            if name == "nested" {
                event.toolName = "Bash"
                event.toolInput = .init(command: "mkdir -p nested")
            }
            let expected = FileStamp.physicalPath(home.url.appending(component: name).path)
            #expect(event.outputPaths.map(FileStamp.physicalPath) == [expected])
            _ = try store.receive(event, agent: agent, connection: connection.id)
            try create(home.url.appending(path: name == "nested" ? "nested/Folder/shot.png" : name))
            event = SessionEvent(
                sessionID: session.key,
                hookEventName: "PostToolUse",
                cwd: home.url.path,
                toolName: event.toolName,
                toolUseID: name,
                toolInput: event.toolInput
            )
            #expect(event.outputPaths.map(FileStamp.physicalPath) == [expected])
            _ = try store.receive(event, agent: agent, connection: connection.id)
        }
        let files = try inventory(session).files
        #expect(files.map { URL(filePath: $0.path).lastPathComponent }.sorted() == ["created", "shot.png"])
        #expect(try remove(files, session) == 2)
        #expect(fm.fileExists(atPath: old.path))
    }

    @Test func directoryDestinationsKeepTheSamePathAcrossHooks() throws {
        let folder = home.url.appending(component: "nested")
        let expected = FileStamp.physicalPath(folder.path)
        let event = SessionEvent(
            sessionID: UUID().uuidString,
            hookEventName: "PreToolUse",
            cwd: home.url.path,
            toolName: "Bash",
            toolInput: .init(command: "mkdir -p ./nested/")
        )
        #expect(event.outputPaths.map(FileStamp.physicalPath) == [expected])
        try create(folder.appending(component: "result"))
        #expect(event.outputPaths.map(FileStamp.physicalPath) == [expected])
    }

    @Test func filesOfAnotherSessionInsideANewFolderStaySeparate() throws {
        let owner = try start()
        let writer = try start()
        let parent = home.url.appending(path: "Outputs")
        let own = try create(parent.appending(component: "own.txt"))
        let other = try create(parent.appending(component: "other.txt"))
        try store.changeSessions { log, _ in
            log.sessions[0].createdOutputs = [parent.path: try FileStamp(parent)]
            log.sessions[1].createdOutputs = [other.path: try FileStamp(other)]
        }
        let first = try inventory(owner)
        #expect(first.files.map(\.path) == [FileStamp.physicalPath(own.path)])
        #expect(try inventory(writer).files.map(\.path) == [FileStamp.physicalPath(other.path)])
        #expect(try remove(first.files, owner) == 1)
        #expect(fm.fileExists(atPath: other.path))
    }

    @Test func directOutputsRespectProtectionAboveTheirRoots() throws {
        let session = try start()
        let project = home.url.appending(path: "Project")
        let source = try create(project.appending(path: "Sources/New.swift"))
        let folder = project.appending(path: "Results")
        let image = try create(folder.appending(path: "Screens/shot.png"))
        let attachment = try create(home.url.appending(path: "Report/Files/capture.png"))
        let packages = home.url.appending(path: "Build/SourcePackages")
        let package = try create(packages.appending(path: "source.swift"))
        try store.changeSessions { log, _ in
            log.sessions[0].createdOutputs = try Dictionary(
                uniqueKeysWithValues: [source, folder, attachment, packages].map { ($0.path, try FileStamp($0)) }
            )
        }
        let before = try inventory(session)
        try create(project.appending(component: ".git"))
        try create(home.url.appending(path: "Report/report.json"))
        let protected = try inventory(session)
        #expect(protected.fileCount == 4)
        #expect(protected.files.allSatisfy { $0.protection != nil })
        #expect(try remove(before.files, session) == 0)
        #expect(try remove(protected.files, session) == 0)
        for url in [source, image, attachment, package] { #expect(fm.fileExists(atPath: url.path)) }
    }

    @Test func reusedOutputPathsBelongToTheNewFile() throws {
        let first = try start()
        let second = try start()
        let output = try create(home.url.appending(component: "report.txt"))
        let previous = try FileStamp(output)
        try fm.moveItem(at: output, to: home.url.appending(component: "original.txt"))
        try create(output)
        try store.changeSessions { log, _ in
            log.sessions[0].createdOutputs = [output.path: previous]
            log.sessions[1].createdOutputs = [output.path: try FileStamp(output)]
        }
        #expect(try inventory(first).files.isEmpty)
        let current = try inventory(second)
        #expect(current.fileCount == 1)
        #expect(try remove(current.files, first) == 0)
        #expect(fm.fileExists(atPath: output.path))
    }

    @Test func manualReviewKeepsNestedFilesAfterTheSessionEnds() throws {
        let session = try start()
        let job = try SessionTemporary.create()
        defer { try? fm.removeItem(at: job.folder) }
        let nested = try create(job.folder.appending(path: "Results/nested.txt"))
        let scratch = try create(store.sessionFolder(session).appending(component: "note.txt"))
        try store.changeSessions { log, _ in
            log.sessions[0].temporary = ["example": job]
            log.sessions[0].scratch = ["note.txt": try FileStamp(scratch)]
        }
        try store.receive(
            SessionEvent(sessionID: session.key, hookEventName: "SessionEnd"),
            agent: .codex,
            connection: connection.id
        )
        try store.receive(
            SessionEvent(sessionID: "another", hookEventName: "SessionStart", cwd: home.url.path),
            agent: .codex,
            connection: connection.id
        )
        #expect(try !store.activeSessions().sessions.contains(where: { $0.id == session.id }))
        let archived = try inventory(session)
        #expect(!archived.active)
        #expect(archived.fileCount == 2)
        #expect(try remove(archived.files.filter { $0.path == FileStamp.physicalPath(scratch.path) }, session) == 1)
        #expect(try store.sessions().sessions.first { $0.id == session.id }?.scratch.isEmpty == true)
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        #expect(try inventory(session).files.map(\.path) == [nested.path])
    }

    @Test @MainActor func selectionIncludesOtherPagesButNeverNewOrProtectedFiles() throws {
        let session = try start()
        let folder = export(session)
        for n in 0...100 { try create(folder.appending(path: "Images/file-\(n)")) }
        try create(folder.appending(path: "Images/SourcePackages/source"))
        try create(folder.appending(component: "elsewhere"))
        let review = SessionFileReview(try inventory(session))
        review.page = 1
        #expect(review.canSelectAll)
        review.selectAll()
        #expect(review.selected.count == 102)
        #expect(!review.canSelectAll)
        #expect(!review.selected.contains { $0.hasSuffix("/SourcePackages/source") })
        let allBytes = review.selectedBytes
        review.selectAll()
        #expect(review.selectedBytes == allBytes)
        review.clear()
        #expect(review.selected.isEmpty && review.selectedBytes == 0)
        #expect(review.canSelectAll)
        review.search = "images/"
        review.selectAll()
        #expect(review.rows.count == 100)
        #expect(review.selected.count == 101)
        review.page = 1
        #expect(review.rows.count == 2)
        review.search = "elsewhere"
        #expect(review.page == 0)
        #expect(review.selected.count == 101)
        let bytes = review.selectedBytes
        review.selectAll()
        #expect(review.selected.count == 102)
        #expect(review.selectedBytes > bytes)
        #expect(review.selectedBytes == allBytes)
        #expect(!review.canSelectAll)
        try create(folder.appending(path: "Images/late"))
        review.replace(with: try inventory(session))
        #expect(review.selected.isEmpty)
        #expect(review.selectedBytes == 0)
        #expect(review.matching.count == 104)
        let summary = try #require(store.filesBySession(home: home.url, only: session.id, summariesOnly: true).first)
        #expect(summary.bytes == review.session.bytes)
        #expect(summary.fileCount == 104 && summary.files.isEmpty)
    }

    @Test func largeSelectionIsIndependentOfHookAndHistoryLimits() async throws {
        for _ in 0..<10 { _ = try start() }
        let session = try start()
        let folder = store.sessionFolder(session)
        let count = ProcessInfo.processInfo.environment["REDLINE_LARGE_FILE_TEST"] == "1" ? 50_000 : 515
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<count {
            try Data([12]).write(to: folder.appending(component: String(index)))
        }
        let files = try inventory(session).files
        #expect(files.count == count)
        let late = try create(folder.appending(component: "late"))
        // On older systems, checking every file for readers can occupy a test worker for several seconds.
        let removed = try await offPool { [store, home] in
            try store.removeSelected(files, session: session.id, home: home.url)
        }
        #expect(removed == count)
        #expect(fm.fileExists(atPath: late.path))
        #expect(try inventory(session).files.count == 1)
    }
}
#endif
