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
    var pending = Set<String>()
    var files: [String] = []
    var scratch: [String: FileStamp] = [:]
    var temporary: [String: SessionTemporary]?
    var waitingForRelease: Bool?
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
            case command
            case background = "run_in_background"
        }
        var filePath: String?
        var command: String?
        var background: Bool?
    }

    enum CodingKeys: String, CodingKey {
        case cwd, reason
        case parentToolUseID = "parent_tool_use_id"
        case sessionID = "session_id"
        case toolUseID = "tool_use_id"
        case hookEventName = "hook_event_name"
        case toolName = "tool_name"
        case agentID = "agent_id"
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
    var agentID: String?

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

    private func recentSessions() throws -> [AgentSession] {
        guard let data = try StoredFile.read(recentFile) else { return [] }
        return try HubPaths.decoder.decode([AgentSession].self, from: data)
    }

    func sessions() throws -> SessionLog {
        var log = try activeSessions()
        let current = Set(log.sessions.map(\.id))
        if current.count < 10 {
            log.sessions += try recentSessions().filter { !current.contains($0.id) }.prefix(10 - current.count)
        }
        return log
    }

    /// Move completed rows out of the file rewritten on each tool event.
    ///
    /// Save the display history first. If interrupted between writes, the active copy wins.
    /// The history can never authorize a cleanup.
    private func archiveFinished(_ log: inout SessionLog) throws {
        let finished = log.sessions.filter(\.canArchive)
        guard !finished.isEmpty else { return }
        let ids = Set(finished.map(\.id))
        let older = try recentSessions().filter { !ids.contains($0.id) }
        try JSONEncoder().encode(Array((finished + older).prefix(10))).write(to: recentFile, options: .atomic)
        log.sessions.removeAll(where: \.canArchive)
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
    func receive(_ event: SessionEvent, agent: Agent, connection: UUID) throws -> String? {
        var replacement: String?
        guard SessionLink.events.contains(event.hookEventName),
            !event.sessionID.isEmpty, event.sessionID.utf8.count <= 256
        else { return nil }
        try changeSessions { log, runs in
            guard log.links[agent.rawValue]?.id == connection else { return }
            let index = log.sessions.firstIndex {
                $0.link == connection && $0.key == event.sessionID && !$0.ended && !$0.interrupted
            }
            if event.hookEventName == "SessionStart" {
                guard index == nil, event.agentID == nil, let cwd = event.cwd, cwd.hasPrefix("/") else { return }
                try archiveFinished(&log)
                guard log.sessions.count < 100 else { return }
                log.links[agent.rawValue]?.verified = true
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
            var session = log.sessions[index]
            switch event.hookEventName {
            case "PreToolUse", "PostToolUse":
                guard let id = event.toolUseID, !id.isEmpty, id.utf8.count <= 256 else { return }
                if event.hookEventName == "PreToolUse" {
                    guard !session.pending.contains(id), session.temporary?[id] == nil else { return }
                    if session.pending.count >= 512 {
                        session.interrupted = true
                    } else {
                        session.pending.insert(id)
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
                    if var call = session.temporary?[id] {
                        call.capture(limit: 256 - session.temporaryCount)
                        session.temporary?[id] = call
                    }
                    // Codex turns a Bash apply_patch call into a child tool and closes only the child.
                    if event.toolName == "apply_patch", let parent = event.parentToolUseID {
                        session.pending.remove(parent)
                    }
                    for file in event.edits where session.files.count < 50 && !session.files.contains(file) {
                        session.files.append(file)
                    }
                }
            case "SessionEnd":
                guard event.agentID == nil else { return }
                session.ended = true
                session.interrupted =
                    !session.pending.isEmpty || ["error", "crash", "interrupt"].contains(event.reason ?? "")
                if !session.interrupted && (runs.limits.cleanScratch || runs.limits.routeTemporary == true) {
                    cleanSession(&session, runs: &runs)
                }
            default: return
            }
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
                !log.sessions[i].interrupted, runs.limits.cleanScratch || runs.limits.routeTemporary == true,
                log.links[log.sessions[i].agent]?.id == log.sessions[i].link
            else { return }
            cleanSession(&log.sessions[i], runs: &runs)
        }
    }

    private func cleanSession(_ session: inout AgentSession, runs: inout RunLedger) {
        let linked = runs.runs.indices.filter { runs.runs[$0].trackingSession == session.id }
        guard linked.allSatisfy({ runs.runs[$0].released != nil || runs.runs[$0].phase == .cancelled }) else {
            session.waitingForRelease = true
            return
        }
        session.waitingForRelease = false
        if runs.limits.routeTemporary == true, let jobs = session.temporary {
            for (id, var job) in jobs {
                session.removed += job.clean()
                session.temporary?[id] = job.files.isEmpty ? nil : job
            }
        }
        guard runs.limits.cleanScratch else { return }
        for (name, stamp) in session.scratch {
            guard let url = try? sessionFile(session, name: name), stamp.removeIfUnchanged(url) else { continue }
            session.scratch[name] = nil
            session.removed += 1
        }
        if session.scratch.isEmpty { _ = rmdir(sessionFolder(session).path(percentEncoded: false)) }
        for i in linked {
            runs.runs[i].sessionEnded = true
            session.removed += cleanTrackedFiles(&runs.runs[i])
        }
    }
}
#endif
