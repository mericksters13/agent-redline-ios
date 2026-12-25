#if os(macOS)
import Darwin
import Foundation

struct SessionLog: Codable, Equatable {
    var links: [String: SessionLink] = [:]
    var sessions: [AgentSession] = []

    func current(_ environment: [String: String]) -> Int? {
        let ids: [(Agent, String?)] = [
            (.codex, environment["CODEX_THREAD_ID"]), (.claude, environment["CLAUDE_CODE_SESSION_ID"]),
        ]
        let matches = ids.compactMap { agent, key -> Int? in
            guard let key, let link = links[agent.rawValue] else { return nil }
            return sessions.firstIndex { $0.link == link.id && $0.key == key && !$0.ended && !$0.interrupted }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

struct AgentSession: Codable, Equatable, Identifiable {
    var id = UUID()
    let link: UUID
    let agent: String
    let key: String
    let project: String
    var activity: SimulatorActivity?
    var pending = Set<String>()
    var files: [String] = []
    var scratch: [String: FileStamp] = [:]
    // Keep only paths that did not exist before the matching tool call.
    var pendingOutputs: [String: [String]]?
    var createdOutputs: [String: FileStamp]?
    var temporary: [String: SessionTemporary]?
    var waitingForRelease: Bool?
    var waitingForCleanup: Bool?
    var scratchOnLowDisk: Bool?
    var commandsOnLowDisk: Bool?
    var simulatorBlock: String?
    var xcodeDevice: UUID?
    var xcodeCall: String?
    var removed = 0

    var temporaryCount: Int { temporary?.values.reduce(0) { $0 + $1.files.count } ?? 0 }
    var ended = false
    var interrupted = false

    var canArchive: Bool { (ended || interrupted) && waitingForRelease != true }
}

/// Never persist the event body.
///
/// Tool input and output can include credentials and source code.
struct SessionEvent: Decodable {
    struct Input: Decodable {
        enum CodingKeys: String, CodingKey {
            case filePath = "file_path"
            case command, action, device, simulatorId
            case background = "run_in_background"
        }
        var filePath: String?
        var command: String?
        var action: String?
        var device: String?
        var simulatorId: String?
        var background: Bool?
    }

    enum CodingKeys: String, CodingKey {
        case cwd, reason, error
        case parentToolUseID = "parent_tool_use_id"
        case sessionID = "session_id"
        case toolUseID = "tool_use_id"
        case hookEventName = "hook_event_name"
        case toolName = "tool_name"
        case agentID = "agent_id"
        case turnID = "turn_id"
        case backgroundTasks = "background_tasks"
        case response = "tool_response"
        case toolInput = "tool_input"
    }

    let sessionID: String
    let hookEventName: String
    var cwd: String?
    var toolName: String?
    var toolUseID: String?
    var parentToolUseID: String?
    var toolInput: Input?
    var reason: String?
    var error: String?
    var agentID: String?
    var turnID: String?
    // Decode only the presence of work. Descriptions and commands stay out of the ledger.
    struct BackgroundTask: Decodable {}
    var backgroundTasks: [BackgroundTask]?
    struct Response: Decodable {
        var launched = false
        enum Keys: String, CodingKey {
            case session = "session_id"
            case backgroundTaskId, status
        }
        init(from decoder: Decoder) throws {
            guard let values = try? decoder.container(keyedBy: Keys.self) else { return }
            launched =
                (try? values.decode(String.self, forKey: .status)) == "async_launched"
                || (try? values.decode(String.self, forKey: .backgroundTaskId)) != nil
                || (try? values.decode(Int.self, forKey: .session)) != nil
                || (try? values.decode(String.self, forKey: .session)) != nil
        }
    }
    var response: Response?

    var edits: [String] {
        guard let cwd, cwd.hasPrefix("/") else { return [] }
        let base = URL(filePath: cwd, directoryHint: .isDirectory)
        func path(_ value: String) -> String? {
            guard !value.isEmpty, value.utf8.count <= 1024, !value.contains("\0") else { return nil }
            return URL(filePath: value, relativeTo: base).standardizedFileURL.path(percentEncoded: false)
        }
        switch toolName {
        case "Write", "Edit", "MultiEdit":
            return [toolInput?.filePath].compactMap { $0.flatMap(path) }
        case "apply_patch":
            guard let patch = toolInput?.command else { return [] }
            let prefixes = ["*** Add File: ", "*** Update File: ", "*** Move to: "]
            return Array(
                patch.split(separator: "\n").lazy.compactMap { line -> String? in
                    guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { return nil }
                    return path(String(line.dropFirst(prefix.count)))
                }.prefix(50)
            )
        default: return []
        }
    }
}

extension RunStore {
    private var sessionFile: URL { root.appending(component: "sessions.json") }

    private var recentFile: URL { root.appending(component: "recent-sessions.json") }

    func activeSessions() throws -> SessionLog {
        guard let data = try StoredFile.read(sessionFile) else { return SessionLog() }
        return try HubPaths.decoder.decode(SessionLog.self, from: data)
    }

    private var cleanupQueueFile: URL { root.appending(component: "session-cleanup.json") }

    private func storedSessions(_ file: URL) throws -> [AgentSession] {
        guard let data = try StoredFile.read(file) else { return [] }
        return try HubPaths.decoder.decode([AgentSession].self, from: data)
    }

    func sessions(includeHistory: Bool = false) throws -> SessionLog {
        var log = try activeSessions()
        let current = Set(log.sessions.map(\.id))
        if includeHistory {
            log.sessions += try storedSessions(recentFile).filter { !current.contains($0.id) }
        } else if current.count < 10 {
            log.sessions += try storedSessions(recentFile).filter { !current.contains($0.id) }.prefix(
                10 - current.count
            )
        }
        return log
    }

    /// Move completed rows out of the file rewritten on each tool event.
    ///
    /// Save the queue and display history before dropping active copies. If interrupted between writes, the active copy wins.
    /// Automatic cleanup never takes its inputs from display history.
    private func archiveFinished(_ log: inout SessionLog) throws {
        let finished = log.sessions.filter(\.canArchive)
        guard !finished.isEmpty else { return }
        let ids = Set(finished.map(\.id))
        let waiting = finished.reversed().filter { $0.waitingForCleanup == true }
        if !waiting.isEmpty {
            var queue = try storedSessions(cleanupQueueFile)
            queue.removeAll { ids.contains($0.id) || log.links[$0.agent]?.id != $0.link }
            queue.append(contentsOf: waiting)
            try JSONEncoder().encode(queue).write(to: cleanupQueueFile, options: .atomic)
        }
        let older = try storedSessions(recentFile).filter { !ids.contains($0.id) }
        try JSONEncoder().encode(Array((finished + older).prefix(10))).write(to: recentFile, options: .atomic)
        log.sessions.removeAll(where: \.canArchive)
    }

    /// Keep the display and automatic queue in sync after a manual removal under the same lock.
    func updateArchivedSession(_ session: AgentSession, replacing original: AgentSession) throws {
        var queue = try storedSessions(cleanupQueueFile)
        if let index = queue.firstIndex(of: original) {
            if session.waitingForCleanup == true {
                queue[index] = session
            } else {
                queue.remove(at: index)
            }
            try JSONEncoder().encode(queue).write(to: cleanupQueueFile, options: .atomic)
        }
        var recent = try storedSessions(recentFile)
        if let index = recent.firstIndex(where: { $0.id == session.id }) {
            recent[index] = session
            try JSONEncoder().encode(recent).write(to: recentFile, options: .atomic)
        }
    }

    /// The same lock serializes agent events, changes to cleanup settings and simulator runs.
    func changeSessions<T>(_ edit: (inout SessionLog, inout RunLedger) throws -> T) throws -> T {
        try change { runs in
            let old = try activeSessions()
            var log = old
            let result = try edit(&log, &runs)
            if old != log {
                try JSONEncoder().encode(log).write(to: sessionFile, options: .atomic)
            }
            return result
        }
    }

    @discardableResult
    func receive(_ event: SessionEvent, agent: Agent, connection: UUID, now: Date = .now) throws -> String? {
        var replacement: String?
        guard SessionLink.installedEvents(agent).contains(event.hookEventName),
            !event.sessionID.isEmpty, event.sessionID.utf8.count <= 256
        else { return nil }
        try changeSessions { log, runs in
            guard log.links[agent.rawValue]?.id == connection else { return }
            let index = log.sessions.firstIndex {
                $0.link == connection && $0.key == event.sessionID && !$0.ended && !$0.interrupted
            }
            if event.hookEventName == "SessionStart" {
                guard event.agentID == nil, let cwd = event.cwd, cwd.hasPrefix("/") else { return }
                if let index {
                    log.sessions[index].observe(event, agent: agent, now: now)
                    log.sessions[index].xcodeCall = nil
                    log.sessions[index].xcodeDevice = nil
                    return
                }
                try archiveFinished(&log)
                guard log.sessions.count < 100 else { return }
                log.links[agent.rawValue]?.verified = true
                log.links[agent.rawValue]?.record(event.hookEventName)
                log.sessions.insert(
                    AgentSession(
                        link: connection,
                        agent: agent.rawValue,
                        key: event.sessionID,
                        project: URL(filePath: cwd).lastPathComponent
                    ),
                    at: 0
                )
                return
            }
            guard let index else { return }
            log.sessions[index].observe(event, agent: agent, now: now)
            // Stop pending launches before an interrupted turn can resume or a later prompt clears the flag.
            if event.agentID == nil, event.hookEventName == "Interrupt" || event.hookEventName == "StopFailure" {
                runs.cancelBoots(for: log.sessions[index].id)
            }
            if event.agentID == nil, SessionLink.events.contains(event.hookEventName) {
                log.links[agent.rawValue]?.record(event.hookEventName)
            }
            if agent == .claude, event.agentID == nil {
                if event.hookEventName == "StopFailure" {
                    log.links[agent.rawValue]?.lastFailure = ClaudeFailure(error: event.error)
                    return
                }
                if event.hookEventName == "Stop" {
                    log.links[agent.rawValue]?.lastFailure = nil
                    return
                }
            }
            var session = log.sessions[index]
            switch event.hookEventName {
            case "PreToolUse", "PostToolUse", "PostToolUseFailure":
                guard let id = event.toolUseID, !id.isEmpty, id.utf8.count <= 256 else {
                    log.sessions[index].activity?.uncertain = true
                    return
                }
                if event.hookEventName == "PreToolUse" {
                    guard !session.pending.contains(id), session.temporary?[id] == nil else { return }
                    if session.pending.count >= 512 {
                        session.interrupted = true
                    } else {
                        session.pending.insert(id)
                        session.beginOutputs(for: event, call: id)
                        if runs.limits.routeTemporary == true,
                            let command = event.temporaryCommand,
                            (session.temporary?.count ?? 0) < 128,
                            let job = try? SessionTemporary.create()
                        {
                            if session.temporary == nil { session.temporary = [:] }
                            session.temporary?[id] = job
                            replacement = "TMPDIR=" + job.folder.path + " " + command
                        }
                    }
                } else {
                    guard session.pending.remove(id) != nil else { return }
                    session.finishOutputs(for: event, call: id)
                    if var call = session.temporary?[id] {
                        call.capture(limit: 256 - session.temporaryCount)
                        session.temporary?[id] = call
                    }
                    // Codex turns a Bash apply_patch call into a child tool and closes only the child.
                    if event.toolName == "apply_patch", let parent = event.parentToolUseID {
                        session.pending.remove(parent)
                        session.pendingOutputs?[parent] = nil
                    }
                    for file in event.edits
                    where event.hookEventName == "PostToolUse" && session.files.count < 50
                        && !session.files.contains(file)
                    {
                        session.files.append(file)
                    }
                }
            case "SessionEnd":
                guard event.agentID == nil else { return }
                session.ended = true
                session.interrupted =
                    !session.pending.isEmpty || session.activity?.busy == true || session.xcodeCall != nil
                    || ["error", "crash", "interrupt"].contains(event.reason ?? "")
                runs.cancelBoots(for: session.id)
                if !session.interrupted {
                    session.scratchOnLowDisk = runs.limits.cleanScratch
                    session.commandsOnLowDisk = runs.limits.routeTemporary == true
                    cleanSession(&session, runs: &runs, manual: false)
                }
            default: return
            }
            if session.interrupted { runs.cancelBoots(for: session.id) }
            log.sessions[index] = session
        }
        return replacement
    }

    /// A new, private file is the only input accepted for automatic chat cleanup.
    ///
    /// Paths reported by an agent are display data and never enter this function.
    func saveScratch(_ name: String, data: Data, environment: [String: String]) throws -> URL {
        try changeSessions { log, _ in
            guard let i = log.current(environment), !log.sessions[i].pending.isEmpty else {
                throw RunProblem("Start this command in a connected Codex or Claude Code chat.")
            }
            let folder = sessionFolder(log.sessions[i])
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            let url = try sessionFile(log.sessions[i], name: name)
            try data.write(to: url, options: .withoutOverwriting)
            log.sessions[i].scratch[name] = try FileStamp(url)
            return url
        }
    }

    func sessionFolder(_ session: AgentSession) -> URL {
        root.appending(component: "chat-\(session.id.uuidString)", directoryHint: .isDirectory)
    }

    private func sessionFile(_ session: AgentSession, name: String) throws -> URL {
        let folder = sessionFolder(session)
        guard try FileStamp(folder).isDirectory, !["", ".", ".."].contains(name),
            !name.contains("/"), !name.contains("\0")
        else { throw RunProblem("Give one temporary filename.") }
        return folder.appending(component: name)
    }

    func resumeCleanup(for owner: UUID) throws {
        try changeSessions { log, runs in
            guard let i = log.sessions.firstIndex(where: { $0.id == owner }),
                log.sessions[i].waitingForRelease == true, log.sessions[i].ended,
                !log.sessions[i].interrupted,
                log.links[log.sessions[i].agent]?.id == log.sessions[i].link
            else { return }
            // A chat can resume while its last simulator is still resetting.
            let waiting = log.sessions[i]
            if log.sessions.contains(where: {
                $0.agent == waiting.agent && $0.key == waiting.key && !$0.ended && !$0.interrupted
            }) {
                log.sessions[i].waitingForRelease = false
                log.sessions[i].waitingForCleanup = true
                return
            }
            cleanSession(&log.sessions[i], runs: &runs, manual: false)
        }
    }

    /// Both paths run under the reservation lock and recheck the current connection.
    @discardableResult
    func cleanSessionFiles(manual: Bool) throws -> Int {
        try changeSessions { log, runs in
            let limits = runs.limits
            guard manual || limits.belowMinimum(freeGB()) else { return 0 }
            var removed = 0
            let links = log.links
            let live = Set(log.sessions.map(\.id))
            let active = log.sessions.filter { !$0.ended && !$0.interrupted }

            func clean(_ session: inout AgentSession) {
                guard session.waitingForCleanup == true, links[session.agent]?.id == session.link,
                    !active.contains(where: { $0.agent == session.agent && $0.key == session.key })
                else { return }
                let before = session.removed
                cleanSession(&session, runs: &runs, manual: manual)
                removed += session.removed - before
            }

            let saved = try storedSessions(cleanupQueueFile)
            var queue = saved.filter { !live.contains($0.id) && links[$0.agent]?.id == $0.link }
            for i in queue.indices {
                guard manual || limits.belowMinimum(freeGB()) else { break }
                clean(&queue[i])
            }
            if saved != queue {
                var recent = try storedSessions(recentFile)
                for i in recent.indices {
                    if let updated = queue.first(where: { $0.id == recent[i].id }) { recent[i] = updated }
                }
                try JSONEncoder().encode(recent).write(to: recentFile, options: .atomic)
                queue.removeAll { $0.waitingForCleanup != true }
                try JSONEncoder().encode(queue).write(to: cleanupQueueFile, options: .atomic)
            }
            for i in log.sessions.indices.reversed() {
                guard manual || limits.belowMinimum(freeGB()) else { break }
                clean(&log.sessions[i])
            }
            for i in runs.runs.indices {
                let run = runs.runs[i]
                guard run.trackingSession == nil, run.sessionEnded, run.released != nil,
                    run.scratchOnLowDisk != nil, manual || (limits.cleanScratch && run.scratchOnLowDisk == true)
                else { continue }
                removed += cleanTrackedFiles(&runs.runs[i]) { manual || limits.belowMinimum(freeGB()) }
            }
            return removed
        }
    }

    private func cleanSession(_ session: inout AgentSession, runs: inout RunLedger, manual: Bool) {
        guard session.ended, !session.interrupted, session.pending.isEmpty else { return }
        let linked = runs.runs.indices.filter { runs.runs[$0].trackingSession == session.id }
        guard linked.allSatisfy({ runs.runs[$0].released != nil || runs.runs[$0].phase == .cancelled }) else {
            session.waitingForRelease = true
            return
        }
        session.waitingForRelease = false
        let limits = runs.limits
        func permitted() -> Bool { manual || limits.belowMinimum(freeGB()) }
        let commands = manual || (session.commandsOnLowDisk == true && limits.routeTemporary == true)
        let scratch = manual || (session.scratchOnLowDisk == true && limits.cleanScratch)
        if let jobs = session.temporary {
            for (id, var job) in jobs {
                // Empty private directories have no files to retain.
                guard job.files.isEmpty || (commands && permitted()) else { continue }
                session.removed += job.clean(while: permitted)
                // A nested output can keep this folder nonempty after all registered files are gone.
                session.temporary?[id] = job.files.isEmpty && !job.original ? nil : job
            }
        }
        if scratch {
            for (name, stamp) in session.scratch {
                guard permitted() else { break }
                guard let url = try? sessionFile(session, name: name), stamp.removeIfUnchanged(url) else { continue }
                session.scratch[name] = nil
                session.removed += 1
            }
            if session.scratch.isEmpty { _ = rmdir(sessionFolder(session).path(percentEncoded: false)) }
        }
        for i in linked {
            runs.runs[i].sessionEnded = true
            if scratch { session.removed += cleanTrackedFiles(&runs.runs[i], while: permitted) }
        }
        session.waitingForCleanup =
            !session.scratch.isEmpty || session.temporaryCount > 0
            || linked.contains { !runs.runs[$0].scratch.isEmpty }
    }
}
#endif
