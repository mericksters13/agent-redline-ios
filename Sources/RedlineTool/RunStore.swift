#if os(macOS)
import Darwin
import Foundation

struct RunProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct SimulatorProfile: Codable, Equatable, Hashable {
    var type: String
    var runtime: String

    var label: String {
        let model = type.replacingOccurrences(of: "-", with: " ")
        let version = runtime.dropFirst(4).replacingOccurrences(of: "-", with: ".")
        return "\(model) · iOS \(version)"
    }
}

struct ManagedSimulator: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var profile: SimulatorProfile
    var lastUsedAt: String?
}

struct RunRequest: Codable, Equatable {
    var key: String
    var session: String
    var agent: String
    var task: String
    var project: String
    var scheme: String
    var profile: SimulatorProfile
}

struct SimulatorRun: Codable, Equatable, Identifiable {
    enum Phase: String, Codable {
        case queued, building, running, resetting, isolated, finished, cancelled, failed

        var holdsDevice: Bool {
            switch self {
            case .building, .running, .resetting, .isolated: true
            default: false
            }
        }
    }

    var id = UUID()
    var request: RunRequest
    var phase = Phase.queued
    var device: UUID?
    var reason: String?
    var buildError: String?
    var bundle: String?
    var released: Date?
    var build: FileStamp?
    var removedBuild = false
    var keepBuild = false
    var scratch: [String: FileStamp] = [:]
    var sessionEnded = false
    var waitingUntil: Date?
    var worker: Int32?
}

struct RunLimits: Codable, Equatable {
    var parallel = 2
    var minimumGB = 20
    var cpuPercent = 85
    var cleanReleased = false
    var cleanLowDisk = false
    var cleanScratch = false
}

struct RunLedger: Codable, Equatable {
    var limits = RunLimits()
    var devices: [ManagedSimulator] = []
    var runs: [SimulatorRun] = []

    var activeCount: Int { runs.filter { $0.phase.holdsDevice && $0.phase != .isolated }.count }

    func occupant(_ id: UUID) -> SimulatorRun? {
        runs.first { $0.device == id && $0.phase.holdsDevice }
    }

    func index(_ id: UUID) throws -> Int {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { throw RunProblem("Unknown run.") }
        return i
    }

    /// Only a caller actively waiting in the queue has priority.
    ///
    /// A departed agent cannot block later requests.
    mutating func claim(_ request: RunRequest, pressure: String?, now: Date = .now) throws -> SimulatorRun {
        if let existing = runs.first(where: { $0.request.key == request.key }) {
            guard existing.request == request else { throw RunProblem("That request ID already has a different job.") }
            guard existing.phase == .queued else { return existing }
        } else {
            guard !runs.contains(where: { $0.request.session == request.session && $0.sessionEnded })
            else { throw RunProblem("That session has ended.") }
            runs.append(SimulatorRun(request: request))
        }
        guard let i = runs.firstIndex(where: { $0.request.key == request.key }) else {
            throw RunProblem("Missing run.")
        }
        let matching = devices.filter { $0.profile == request.profile }
        if let pressure {
            runs[i].reason = pressure
        } else if activeCount >= limits.parallel {
            runs[i].reason = "All run slots are in use."
        } else if runs.contains(where: { $0.phase == .building }) {
            runs[i].reason = "Another build is in progress."
        } else if runs[..<i].contains(where: {
            $0.phase == .queued && ($0.waitingUntil ?? .distantPast) > now && $0.request.profile == request.profile
        }) {
            runs[i].reason = "An earlier request is waiting for this model."
        } else if let free = matching.first(where: { occupant($0.id) == nil }) {
            runs[i].phase = .building
            runs[i].worker = getpid()
            runs[i].device = free.id
            runs[i].reason = nil
            runs[i].waitingUntil = nil
        } else {
            runs[i].reason =
                matching.isEmpty ? "Create this model in Simulators." : "No clean matching simulator is free."
        }
        return runs[i]
    }
}

/// All clients coordinate through a short file lock.
///
/// Xcode, simulator commands and report copies run outside the lock.
///
/// A missing file starts a pool. Unreadable state must never restart one.
struct RunStore: Sendable {
    let root: URL

    init(_ paths: HubPaths) {
        root = paths.root.appending(path: "runs", directoryHint: .isDirectory)
    }

    func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    func build(_ id: UUID) -> URL { folder(id).appending(path: "DerivedData", directoryHint: .isDirectory) }
    func scratch(_ id: UUID) -> URL { folder(id).appending(path: "Scratch", directoryHint: .isDirectory) }
    func reports(_ id: UUID) -> URL { folder(id).appending(path: "Reports", directoryHint: .isDirectory) }

    func read() throws -> RunLedger { try change { $0 } }

    func change<T>(_ edit: (inout RunLedger) throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard try FileStamp(root).isDirectory else { throw RunProblem("Invalid run folder.") }
        let lock = open(root.appending(path: "pool.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw RunProblem("Cannot open the run lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw RunProblem("Cannot lock the run queue.") }
        let file = root.appending(path: "pool.json")
        let old: RunLedger
        do {
            old = try HubPaths.decoder.decode(RunLedger.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            old = RunLedger()
        }
        var ledger = old
        // A dead process cannot vouch for a build or reset. Hold its device and its files
        // for explicit review. A reused PID errs on the side of keeping the reservation.
        for i in ledger.runs.indices {
            let run = ledger.runs[i]
            guard run.phase == .building || run.phase == .resetting, let pid = run.worker,
                pid > 0, kill(pid, 0) != 0, errno == ESRCH
            else { continue }
            ledger.runs[i].phase = .isolated
            ledger.runs[i].worker = nil
            ledger.runs[i].keepBuild = true
            ledger.runs[i].buildError = "The worker stopped unexpectedly."
            ledger.runs[i].reason = "Check that Xcode stopped before retrying the reset."
        }
        let result = try edit(&ledger)
        if ledger != old {
            try HubPaths.encoder.encode(ledger).write(to: file, options: .atomic)
        }
        return result
    }
}
#endif
