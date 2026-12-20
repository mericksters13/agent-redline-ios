#if os(macOS)
import Foundation

extension RunStore {
    /// Include all open sessions and the recent history, even with more than ten chats connected.
    func filesBySession(home: URL = AgentSettings.homeDirectory(), only id: UUID? = nil, summariesOnly: Bool = false)
        throws -> [SessionFiles]
    {
        let (log, ledger) = try change { (try sessions(includeHistory: true), $0) }
        let exports = Self.exportFolders(home: home, sessions: log.sessions)
        let database = CodexThreads.newestDatabase(in: home.appending(path: ".codex"))
        var results = [SessionFiles]()
        for session in log.sessions where id == nil || id == session.id {
            try Task.checkCancellation()
            let runs = ledger.runs.filter { $0.trackingSession == session.id }
            let agent = Agent(rawValue: session.agent)?.name ?? session.agent
            let label = session.agent == Agent.codex.rawValue ? CodexThreads.title(of: session.key, in: database) : nil
            let title = label ?? runs.last?.request.task ?? session.project
            let state = session.interrupted ? "Interrupted" : session.ended ? "Ended" : "Open"
            let lastActivity = session.activity.map {
                Date(timeIntervalSince1970: $0.lastEvent).formatted(date: .abbreviated, time: .shortened)
            }
            let subtitle = [agent, title == session.project ? nil : session.project, state, lastActivity]
                .compactMap { $0 }.joined(separator: " · ")
            var inventory = SessionFiles(id: session.id, title: title, subtitle: subtitle, active: !session.ended)
            let roots = locations(for: session, ledger: ledger, home: home, exports: exports[session.id] ?? [])
            // A later session may create a different file at an earlier session's path.
            let otherFiles = log.sessions.lazy.filter { $0.id != session.id }.flatMap {
                ($0.createdOutputs ?? [:]).values
            }
            let otherOutputs = Dictionary(grouping: otherFiles, by: \.device).mapValues { Set($0.map(\.inode)) }
            try inventory.scan(roots, excluding: otherOutputs, summariesOnly: summariesOnly)
            if log.links[session.agent]?.id != session.link {
                inventory.disconnected = true
            }
            if session.createdOutputs?.count == 256 { inventory.incomplete = true }
            results.append(inventory)
        }
        return results.sorted { $0.bytes > $1.bytes }
    }

    /// Match the exact chat UUID without walking the rest of the home folder.
    static func exportFolders(home: URL, sessions: [AgentSession]) -> [UUID: [URL]] {
        var owners = [UUID: UUID]()
        for session in sessions where session.agent == Agent.codex.rawValue {
            if let key = UUID(uuidString: session.key), owners[key] == nil { owners[key] = session.id }
        }
        guard !owners.isEmpty else { return [:] }
        let codex = home.appending(path: ".codex")
        func directories(_ parent: URL) -> [URL] {
            guard SessionLocation(parent, kind: .exports) != nil else { return [] }
            return
                (try? FileManager.default.contentsOfDirectory(
                    at: parent,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
        }
        var parents = [codex.appending(path: "visualizations")]
        for length in [4, 2, 2] {
            parents = parents.flatMap(directories).filter {
                $0.lastPathComponent.count == length && $0.lastPathComponent.allSatisfy(\.isNumber)
            }
        }
        parents.append(codex.appending(path: "outputs"))
        var result = [UUID: [URL]]()
        for folder in parents.flatMap(directories) {
            if let id = UUID(uuidString: folder.lastPathComponent), let owner = owners[id] {
                result[owner, default: []].append(folder)
            }
        }
        return result
    }

    func locations(for session: AgentSession, ledger: RunLedger, home: URL, exports: [URL]) -> [SessionLocation] {
        var roots = exports.compactMap { SessionLocation($0, kind: .exports) }
        if let location = SessionLocation(sessionFolder(session), kind: .temporary) { roots.append(location) }
        for job in session.temporary?.values ?? [:].values {
            if let location = SessionLocation(job.folder, kind: .temporary, owner: job.directory) {
                roots.append(location)
            }
        }
        for run in ledger.runs where run.trackingSession == session.id {
            if let location = SessionLocation(scratch(run.id), kind: .temporary, run: run.id) { roots.append(location) }
            let reason = run.keepBuild ? "Pinned build" : run.released == nil ? "Active build" : nil
            if !run.removedBuild,
                let location = SessionLocation(
                    build(run.id),
                    kind: .build,
                    owner: run.build,
                    run: run.id,
                    readOnly: reason,
                    released: run.released
                )
            {
                roots.append(location)
            }
            if run.phase == .running, let devices = try? ledger.reservation(run.id, phase: .running) {
                for device in devices {
                    let bundle = device.id == run.device ? run.bundle : run.companionBundle
                    let created = try? folder(run.id).resourceValues(forKeys: [.creationDateKey]).creationDate
                    let since = run.bootedAt ?? created?.timeIntervalSince1970 ?? run.phaseStartedAt
                    roots += Self.appFolders(home: home, device: device.id, run: run, bundle: bundle, since: since)
                }
            }
        }
        let worktrees = FileStamp.physicalPath(home.appending(path: ".codex/worktrees").path) + "/"
        for (path, owner) in (session.createdOutputs ?? [:]).sorted(by: { $0.key < $1.key }) {
            let visiblePath = path.hasPrefix(worktrees) ? String(path.dropFirst(worktrees.count)) : path
            guard !visiblePath.split(separator: "/").contains(where: { $0.hasPrefix(".") && $0 != ".build" }),
                !path.hasPrefix(FileStamp.physicalPath(root.path) + "/"), !path.contains("/CoreSimulator/Devices/"),
                !roots.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }),
                let location = SessionLocation(URL(filePath: path), kind: .output, owner: owner)
            else { continue }
            roots.append(location)
        }
        return roots
    }

    private static func appFolders(home: URL, device: UUID, run: SimulatorRun, bundle: String?, since: TimeInterval?)
        -> [SessionLocation]
    {
        let apps = home.appending(path: "Library/Developer/CoreSimulator/Devices")
            .appending(component: device.uuidString).appending(path: "data/Containers/Data/Application")
        guard SessionLocation(apps, kind: .simulator) != nil,
            let children = try? FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
        else { return [] }
        var result = [SessionLocation]()
        for container in children where UUID(uuidString: container.lastPathComponent) != nil {
            let meta = container.appending(component: ".com.apple.mobile_container_manager.metadata.plist")
            guard SessionLocation(container, kind: .simulator) != nil,
                let file = try? FileStamp(meta), !file.isDirectory,
                let data = try? Data(contentsOf: meta),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let owner = plist["MCMMetadataIdentifier"] as? String, !owner.isEmpty,
                owner == bundle
                    || (bundle == nil && run.sessionBoot == true && run.bootedAt != nil
                        && !owner.hasPrefix("com.apple."))
            else { continue }
            for name in ["Documents", "tmp", "Library/Caches"] {
                if let location = SessionLocation(
                    container.appending(path: name),
                    kind: .simulator,
                    run: run.id,
                    since: since
                ) {
                    result.append(location)
                }
            }
        }
        return result
    }
}
#endif
