#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import RedlineTool

struct AgentSessionTests {
    private let root = TemporaryFolder("AgentSessions")
    private var store: RunStore { RunStore(HubPaths(root: root.url)) }
    private var settings: URL { root.url.appending(component: "settings.json") }
    private var env: [String: String] { ["CODEX_THREAD_ID": "first"] }

    private func connect(_ agent: Agent = .codex) throws -> UUID {
        try store.setTracking(agent, executable: "/usr/bin/true", file: settings)
        return try #require(store.sessions().links[agent.rawValue]?.id)
    }

    private func event(_ name: String, _ link: UUID, key: String = "first", call: String = "tool") throws {
        try store.receive(
            SessionEvent(
                sessionID: key,
                hookEventName: name,
                cwd: root.url.path,
                toolName: "Bash",
                toolUseID: call
            ),
            agent: .codex,
            connection: link
        )
    }

    private func begin(clean: Bool = true) throws -> UUID {
        let id = try connect()
        try store.change {
            $0.limits.cleanScratch = clean
            $0.limits.minimumGB = Int.max
        }
        try event("SessionStart", id)
        try event("PreToolUse", id)
        return id
    }

    @Test(arguments: Agent.allCases) func connectingTwicePreservesOtherSettings(_ agent: Agent) throws {
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let source: [String: Any] = [
            "permissions": ["allow": ["Read"]],
            "hooks": [
                "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "other"]]]],
                "UserPromptSubmit": [["hooks": [["type": "command", "command": "report"]]]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: source).write(to: settings)
        let id = try connect(agent)
        let original = try Data(contentsOf: settings)
        #expect(try connect(agent) == id)
        #expect(try Data(contentsOf: settings) == original)
        let link = try #require(store.sessions().links[agent.rawValue])
        #expect(!link.verified && link.installed(agent, in: settings))
        try store.setTracking(agent, executable: nil, file: settings)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? NSDictionary)
        #expect(saved.isEqual(to: source))
        #expect(try store.sessions().links.isEmpty)
    }

    @Test func malformedAndDisabledHooksStayUntouched() throws {
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        for input in ["{", #"{"hooks":{"SessionEnd":"broken"}}"#, #"{"disableAllHooks":true}"#] {
            let data = Data(input.utf8)
            try data.write(to: settings)
            #expect(throws: (any Error).self) { try connect() }
            #expect(try Data(contentsOf: settings) == data)
            #expect(try store.sessions().links.isEmpty)
        }
    }

    @Test func changedHooksAndLateEventsCannotVerifyAReplacement() throws {
        let old = try begin()
        let file = try store.saveScratch("one", data: Data(), environment: env)
        try Data("{}".utf8).write(to: settings)
        let replacement = try connect()
        #expect(replacement != old)
        try event("PostToolUse", old)
        try event("SessionEnd", old)
        try event("SessionStart", old)
        let state = try store.sessions()
        #expect(state.links["codex"]?.verified == false)
        #expect(state.sessions.count == 1 && state.sessions[0].interrupted)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func successfulMatchedEditsSaveOnlyPaths() throws {
        let link = try begin()
        let post = SessionEvent(
            sessionID: "first",
            hookEventName: "PostToolUse",
            cwd: root.url.path,
            toolName: "apply_patch",
            toolUseID: "tool",
            toolInput: .init(command: "*** Add File: sample.swift\n+private text\n*** Update File: next.swift")
        )
        try store.receive(post, agent: .codex, connection: link)
        try store.receive(post, agent: .codex, connection: link)
        var unpaired = post
        unpaired.toolName = "Write"
        unpaired.toolInput = .init(filePath: "/unverified")
        try store.receive(unpaired, agent: .codex, connection: link)
        let log = try store.sessions()
        #expect(
            log.sessions.first?.files.map { URL(filePath: $0).lastPathComponent } == ["sample.swift", "next.swift"]
        )
        #expect(!String(decoding: try HubPaths.encoder.encode(log), as: UTF8.self).contains("private text"))
    }

    @Test func parallelChatsProtectUnfinishedWorkAndSourceFiles() throws {
        let id = try begin()
        try event("SessionStart", id, key: "second")
        try event("PreToolUse", id, key: "second")
        let owned = try store.saveScratch("note", data: Data(), environment: env)
        let other = try store.saveScratch("note", data: Data(), environment: ["CODEX_THREAD_ID": "second"])
        #expect(owned != other)
        #expect(throws: (any Error).self) { try store.saveScratch("note", data: Data(), environment: env) }
        #expect(throws: RunProblem.self) { try store.saveScratch("../elsewhere", data: Data(), environment: env) }
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        try event("SessionEnd", id)
        try event("SessionEnd", id, key: "second")
        #expect(!FileManager.default.fileExists(atPath: owned.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        let sessions = try store.sessions().sessions
        #expect(sessions.first?.interrupted == true)
        #expect(sessions.last?.removed == 1)
    }

    @Test func keepChangedSharedAndUnregisteredFiles() throws {
        let id = try begin()
        let changed = try store.saveScratch("changed", data: Data(), environment: env)
        let shared = try store.saveScratch("shared", data: Data(), environment: env)
        let linked = try store.saveScratch("linked", data: Data(), environment: env)
        let source = root.url.appending(component: "source")
        try Data([1]).write(to: source)
        try Data([2]).write(to: changed)
        let manager = FileManager.default
        try manager.linkItem(at: shared, to: root.url.appending(component: "other"))
        try manager.removeItem(at: linked)
        try manager.createSymbolicLink(at: linked, withDestinationURL: source)
        let unknown = shared.deletingLastPathComponent().appending(component: "unknown")
        try Data([3]).write(to: unknown)
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        for url in [changed, shared, linked, source, unknown] { #expect(manager.fileExists(atPath: url.path)) }
        #expect(try store.sessions().sessions.first?.removed == 0)
    }

    @Test func optOutAndResumeKeepTheOldFile() throws {
        let id = try begin(clean: false)
        let saved = try store.saveScratch("note", data: Data(), environment: env)
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        try store.change { $0.limits.cleanScratch = true }
        try event("SessionStart", id)
        try event("SessionEnd", id)
        #expect(try store.sessions().sessions.count == 2)
        #expect(FileManager.default.fileExists(atPath: saved.path))
    }

    @Test func endingAChatOnlyCleansItsReleasedRuns() throws {
        let id = try begin()
        let owner = try #require(store.sessions().sessions.first?.id)
        let request = RunRequest(
            key: "a",
            session: "same",
            agent: "Codex",
            task: "test",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: SimulatorProfile(type: "iPhone", runtime: "iOS")
        )
        let first = SimulatorRun(request: request, phase: .running, trackingSession: owner)
        let other = SimulatorRun(request: request, phase: .running, trackingSession: UUID())
        try store.change { $0.runs = [first, other] }
        for run in [first, other] {
            try store.prepare(run.id)
            try Data([1]).write(to: store.scratch(run.id).appending(component: "temporary"))
            try store.track(run.id, name: "temporary")
        }
        try store.change { $0.runs[0].released = .now }
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        let runs = try store.read().runs
        #expect(runs.first?.scratch.isEmpty == true)
        #expect(runs.last?.scratch.count == 1)
        #expect(try store.sessions().sessions.first?.removed == 1)
    }

    @Test(arguments: [false, true]) func anActiveReservationKeepsSessionFiles(resumed: Bool) throws {
        let id = try begin()
        let owner = try #require(store.sessions().sessions.first?.id)
        let request = RunRequest(
            key: "a",
            session: "same",
            agent: "Codex",
            task: "test",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: SimulatorProfile(type: "iPhone", runtime: "iOS")
        )
        try store.change { $0.runs = [SimulatorRun(request: request, phase: .running, trackingSession: owner)] }
        let saved = try store.saveScratch("note", data: Data(), environment: env)
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(try store.sessions().sessions.first?.waitingForRelease == true)
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        if resumed {
            try event("SessionStart", id)
        } else {
            try store.change { $0.limits.minimumGB = 0 }
        }
        try store.change {
            $0.runs[0].released = .now
            $0.runs[0].phase = .finished
        }
        try store.resumeCleanup(for: owner)
        #expect(FileManager.default.fileExists(atPath: saved.path))
        if resumed {
            #expect(try store.cleanSessionFiles(manual: true) == 0)
            #expect(FileManager.default.fileExists(atPath: saved.path))
            return
        }
        #expect(try store.cleanSessionFiles(manual: true) == 1)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(try store.sessions().sessions.first?.waitingForRelease == false)
    }

    @Test func finishedHistoryStaysOutOfTheActiveLog() throws {
        let link = try begin()
        try event("SessionStart", link, key: "live")
        for n in 0..<15 {
            let key = "chat-\(n)"
            try event("SessionStart", link, key: key)
            try event("SessionEnd", link, key: key)
        }
        try event("SessionStart", link, key: "next")
        let active = try store.activeSessions().sessions
        #expect(active.map(\.key) == ["next", "live", "first"])
        let recent = try store.sessions().sessions
        #expect(recent.count == 10)
        #expect(recent[3].key == "chat-14")
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        #expect(try store.activeSessions().sessions.last?.ended == true)
    }

    @Test func diskMinimumIsStrictAndUnknownCapacityProtectsFiles() {
        let limits = RunLimits(minimumGB: 40)
        #expect(!limits.belowMinimum(nil))
        #expect(!limits.belowMinimum(41))
        #expect(!limits.belowMinimum(40))
        #expect(limits.belowMinimum(39))
    }

    @Test func waitForPressureBeyondTheDashboardHistory() throws {
        let link = try begin()
        try store.change { $0.limits.minimumGB = 0 }
        let file = try store.saveScratch("kept", data: Data([7]), environment: env)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        try store.relieveDisk()
        #expect(try Data(contentsOf: file) == Data([7]))
        #expect(try store.sessions().sessions.first?.waitingForCleanup == true)
        for n in 0..<12 {
            try event("SessionStart", link, key: "next-\(n)")
            try event("SessionEnd", link, key: "next-\(n)")
        }
        #expect(try !store.sessions().sessions.contains { $0.key == "first" })
        try store.change { $0.limits.minimumGB = Int.max }
        try store.relieveDisk()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try store.cleanSessionFiles(manual: true) == 0)
    }

    @Test func manualCleanupProtectsActiveChangedAndInterruptedFiles() throws {
        let link = try begin(clean: false)
        try store.change { $0.limits.minimumGB = 0 }
        let kept = try store.saveScratch("changed", data: Data([1]), environment: env)
        let disposable = try store.saveScratch("delete", data: Data([2]), environment: env)
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        try Data([1, 2, 3]).write(to: kept)
        try event("SessionStart", link, key: "other")
        try event("PreToolUse", link, key: "other")
        let active = try store.saveScratch("other", data: Data([4]), environment: ["CODEX_THREAD_ID": "other"])
        #expect(try store.cleanSessionFiles(manual: true) == 1)
        #expect(!FileManager.default.fileExists(atPath: disposable.path))
        #expect(try store.sessions().sessions.last?.removed == 1)
        try event("SessionEnd", link, key: "other")
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        #expect(try Data(contentsOf: kept) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: active) == Data([4]))
    }

    @Test func disconnectedAndResumedSessionsKeepDeferredFiles() throws {
        let link = try begin()
        try store.change { $0.limits.minimumGB = 0 }
        let file = try store.saveScratch("file", data: Data([1]), environment: env)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        try event("SessionStart", link)
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        try store.setTracking(.codex, executable: nil, file: settings)
        _ = try connect()
        try store.change { $0.limits.minimumGB = Int.max }
        try store.relieveDisk()
        #expect(try store.cleanSessionFiles(manual: true) == 0)
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test func disablingCleanupProtectsDeferredFiles() throws {
        let link = try begin()
        try store.change { $0.limits.minimumGB = 0 }
        let file = try store.saveScratch("kept", data: Data([1]), environment: env)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        try store.change {
            $0.limits.minimumGB = Int.max
            $0.limits.cleanScratch = false
            $0.limits.cleanLowDisk = true
        }
        try store.relieveDisk()
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test @MainActor func cleanupFeedbackCountsOnlyTheLatestAction() async throws {
        let link = try begin(clean: false)
        _ = try store.saveScratch("file", data: Data([1]), environment: env)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        let model = RunModel(store: store)
        model.page = .cleanup
        #expect(model.lastCleanupCount == nil)
        for expected in [1, 0] {
            model.cleanUpNow()
            while model.busy { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.error == nil)
            #expect(model.lastCleanupCount == expected)
            #expect(model.sessionLog.sessions.first?.removed == 1)
        }
    }

    @Test @MainActor func savingLimitsRefreshesCleanupResultsWhileCovered() async throws {
        let link = try begin()
        try store.change { $0.limits.minimumGB = 0 }
        let file = try store.saveScratch("queued", data: Data([1]), environment: env)
        try event("PostToolUse", link)
        try event("SessionEnd", link)
        let model = RunModel(store: store)
        model.page = .cleanup
        await model.refresh()
        #expect(model.sessionLog.sessions.first?.waitingForCleanup == true)
        model.page = .limits
        model.dashboardVisible = false
        var limits = model.ledger.limits
        limits.minimumGB = Int.max
        model.update(limits)
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.sessionLog.sessions.first?.removed == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func openFileStaysOnDisk() throws {
        let id = try begin()
        let file = try store.saveScratch("open", data: Data(), environment: env)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try event("PostToolUse", id)
        try event("SessionEnd", id)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
