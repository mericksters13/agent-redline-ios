#if os(macOS)
import Foundation

extension RunStore {
    /// Manual review uses the exact files shown in the confirmation, never a recursive delete.
    ///
    /// Refresh first to catch changes to roots, protected folders and simulator reservations.
    func removeSelected(_ selection: [SessionFile], session id: UUID, home: URL = AgentSettings.homeDirectory()) throws
        -> Int
    {
        guard !selection.isEmpty else { return 0 }
        guard let current = try filesBySession(home: home, only: id).first else { return 0 }
        let requested = Dictionary(
            selection.filter { $0.protection == nil }.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let valid = current.files.filter { $0.protection == nil && requested[$0.path] == $0 }
        var count = 0
        // Keep hooks responsive during large removals. A device cannot change hands inside a batch.
        for start in stride(from: 0, to: valid.count, by: 128) {
            try Task.checkCancellation()
            let batch = valid[start..<min(start + 128, valid.count)]
            try changeSessions { log, ledger in
                let history = try sessions(includeHistory: true)
                guard var session = history.sessions.first(where: { $0.id == id }),
                    history.links[session.agent]?.id == session.link
                else { return }
                let original = session
                for file in batch {
                    if let runID = file.location.run {
                        guard let run = ledger.runs.first(where: { $0.id == runID }), run.trackingSession == id else {
                            continue
                        }
                        if file.location.kind == .simulator {
                            guard run.phase == .running, (try? ledger.reservation(runID, phase: .running)) != nil else {
                                continue
                            }
                        } else if file.location.kind == .build {
                            guard run.released != nil, !run.keepBuild, !run.removedBuild else { continue }
                        }
                    }
                    let url = URL(filePath: file.path)
                    if file.location.kind == .build, let runID = file.location.run {
                        guard (try? withBuildLock(runID) { file.stamp.removeIfUnchanged(url) }) == true else {
                            continue
                        }
                    } else {
                        guard file.stamp.removeIfUnchanged(url) else { continue }
                    }
                    count += 1
                    let name = url.lastPathComponent
                    if let runID = file.location.run, let i = ledger.runs.firstIndex(where: { $0.id == runID }),
                        ledger.runs[i].scratch[name] == file.stamp
                    {
                        ledger.runs[i].scratch[name] = nil
                    }
                    if file.location.kind == .temporary { session.forgetRemoved(file) }
                    if file.location.kind == .output && session.createdOutputs?[file.path] == file.stamp {
                        session.createdOutputs?[file.path] = nil
                    }
                }
                guard session != original else { return }
                if session.waitingForCleanup == true {
                    session.waitingForCleanup =
                        !session.scratch.isEmpty || session.temporaryCount > 0
                        || ledger.runs.contains { $0.trackingSession == id && !$0.scratch.isEmpty }
                }
                if let index = log.sessions.firstIndex(where: { $0.id == id }) {
                    log.sessions[index] = session
                } else {
                    try updateArchivedSession(session, replacing: original)
                }
            }
        }
        return count
    }
}

extension AgentSession {
    mutating func forgetRemoved(_ file: SessionFile) {
        let name = URL(filePath: file.path).lastPathComponent
        if scratch[name] == file.stamp { scratch[name] = nil }
        if let call = temporary?.first(where: { $0.value.files[name] == file.stamp })?.key {
            temporary?[call]?.files[name] = nil
        }
        removed += 1
    }
}
#endif
