#if os(macOS)
import Darwin
import Foundation
import notify

struct RunProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct SimulatorProfile: Codable, Equatable, Hashable {
    var type: String
    var runtime: String

    var isWatch: Bool { runtime.hasPrefix("watchOS-") }

    var label: String {
        let model = type.replacingOccurrences(of: "-", with: " ")
        let os = isWatch ? "watchOS" : "iOS"
        let version = runtime.dropFirst(os.count + 1).replacingOccurrences(of: "-", with: ".")
        return "\(model) · \(os) \(version)"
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
    var companion: SimulatorProfile?

    var profiles: [SimulatorProfile] { [profile] + [companion].compactMap { $0 } }
    var pairsWatch: Bool { companion?.isWatch == true }

    func validateCombination() throws {
        if companion != nil && (profile.isWatch || (pairsWatch && !profile.type.hasPrefix("iPhone-"))) {
            throw RunProblem("Use an iPhone as the primary device for a Watch pair.")
        }
    }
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
    var phase = Phase.queued {
        didSet {
            guard phase != oldValue else { return }
            phaseStartedAt = Date.now.timeIntervalSince1970
        }
    }
    var phaseStartedAt: TimeInterval?

    /// Older runs can still have a release or boot time.
    var statusDate: Date? {
        if let phaseStartedAt { return Date(timeIntervalSince1970: phaseStartedAt) }
        switch phase {
        case .finished, .failed: return released
        case .running: return bootedAt.map(Date.init(timeIntervalSince1970:))
        default: return nil
        }
    }

    // Keep the original primary fields so single-device ledgers remain readable.
    var device: UUID?
    var companionDevice: UUID?
    var companionBundle: String?
    var pairID: UUID?
    var archivedReports: Int?
    var deviceIDs: [UUID] { [device, companionDevice].compactMap { $0 } }
    var reason: String?
    var buildError: String?
    var bundle: String?
    // The app was already built or building when setup added Redline.
    var needsReportRebuild: Bool?
    var released: Date?
    var build: FileStamp?
    var removedBuild = false
    var keepBuild = false
    var scratch: [String: FileStamp] = [:]
    var trackingSession: UUID?
    var sessionBoot: Bool?
    var bootedAt: TimeInterval?
    var requestedDevice: UUID?
    // Older queues only recorded the selected profile. Keep those requests pinned.
    var requestedAnyPhone: Bool?

    var waitingForBoot: Bool { sessionBoot == true && phase == .queued }
    var sessionEnded = false
    var scratchOnLowDisk: Bool?
    var waitingUntil: Date?
    var worker: Int32?
}

struct RunLimits: Codable, Equatable {
    /// Maximum simultaneous simulators, counting both members of a pair.
    var parallel = 2
    static let simlessRange = 1...32
    var simlessBuilds = 2
    var simlessHosts = 4
    var minimumGB = 20
    var cpuPercent = 85
    var cleanReleased = false
    var cleanLowDisk = false
    var cleanScratch = false
    var routeTemporary: Bool?

    func belowMinimum(_ free: Int?) -> Bool {
        guard let free else { return false }
        return free < minimumGB
    }
}

extension RunLimits {
    /// Pools created before Simless routing have no build or host limits.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        parallel = try values.decode(Int.self, forKey: .parallel)
        simlessBuilds = try values.decodeIfPresent(Int.self, forKey: .simlessBuilds) ?? simlessBuilds
        simlessHosts = try values.decodeIfPresent(Int.self, forKey: .simlessHosts) ?? simlessHosts
        guard Self.simlessRange.contains(simlessBuilds), Self.simlessRange.contains(simlessHosts)
        else { throw RunProblem("Invalid Simless limits.") }
        minimumGB = try values.decode(Int.self, forKey: .minimumGB)
        cpuPercent = try values.decode(Int.self, forKey: .cpuPercent)
        cleanReleased = try values.decode(Bool.self, forKey: .cleanReleased)
        cleanLowDisk = try values.decode(Bool.self, forKey: .cleanLowDisk)
        cleanScratch = try values.decode(Bool.self, forKey: .cleanScratch)
        routeTemporary = try values.decodeIfPresent(Bool.self, forKey: .routeTemporary)
    }
}

struct RunLedger: Codable, Equatable {
    var setupDismissed: Bool?
    var setupPending: Bool?
    var setupIntent: SetupIntent?
    var setupLimitsReviewed: Bool?
    var limits = RunLimits()
    var devices: [ManagedSimulator] = []
    var runs: [SimulatorRun] = []
    var verifications: [VerificationActivity]?

    var activeCount: Int { runs.filter { $0.phase.holdsDevice && $0.phase != .isolated }.count }

    var simulatorCount: Int {
        runs.filter { $0.phase.holdsDevice && $0.phase != .isolated }.reduce(0) { $0 + $1.deviceIDs.count }
    }

    func occupant(_ id: UUID) -> SimulatorRun? {
        runs.first { $0.deviceIDs.contains(id) && $0.phase.holdsDevice }
    }

    /// Revalidate every member, in request order, before operating on either device.
    func reservation(_ id: UUID, phase: SimulatorRun.Phase) throws -> [ManagedSimulator] {
        let run = runs[try index(id)]
        guard run.phase == phase, phase.holdsDevice, run.device != nil,
            run.deviceIDs.count == run.request.profiles.count,
            Set(run.deviceIDs).count == run.deviceIDs.count
        else { throw RunProblem("Incomplete reservation.") }
        return try zip(run.deviceIDs, run.request.profiles).map { key, profile in
            guard let owned = devices.first(where: { $0.id == key && $0.profile == profile }),
                runs.filter({ $0.phase.holdsDevice && $0.deviceIDs.contains(key) }).map(\.id) == [id]
            else { throw RunProblem("The reservation changed.") }
            return owned
        }
    }

    /// Either return the complete set or hold nothing, even if both profiles are identical.
    private func available(_ profiles: [SimulatorProfile], preferredDevice: UUID? = nil) -> [ManagedSimulator]? {
        var selected: [ManagedSimulator] = []
        for profile in profiles {
            guard
                let free = devices.first(where: { device in
                    (preferredDevice == nil || preferredDevice == device.id) && device.profile == profile
                        && occupant(device.id) == nil && !selected.contains { $0.id == device.id }
                })
            else { return nil }
            selected.append(free)
        }
        return selected
    }

    func index(_ id: UUID) throws -> Int {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { throw RunProblem("Unknown run.") }
        return i
    }

    private func canReserve(_ waiting: SimulatorRun) -> Bool {
        if waiting.waitingForBoot {
            return devices.contains { waiting.matchesBoot($0) && occupant($0.id) == nil }
        }
        return available(waiting.request.profiles, preferredDevice: waiting.requestedDevice) != nil
    }

    /// Preserve the order of intercepted boots even after the hub closes.
    ///
    /// Other requests yield only while the hub or a CLI caller is waiting.
    mutating func claim(
        _ request: RunRequest,
        pressure: String?,
        now: Date = .now,
        preferredDevice: UUID? = nil,
        sessionBoot: Bool = false
    ) throws -> SimulatorRun {
        try request.validateCombination()
        if let existing = runs.first(where: { $0.request.key == request.key }) {
            guard existing.request == request else { throw RunProblem("That request ID already has a different job.") }
            guard existing.phase == .queued else { return existing }
        } else {
            guard !runs.contains(where: { $0.request.session == request.session && $0.sessionEnded })
            else { throw RunProblem("That session has ended.") }
            var run = SimulatorRun(request: request, phaseStartedAt: now.timeIntervalSince1970)
            if sessionBoot { run.sessionBoot = true }
            runs.append(run)
        }
        guard let i = runs.firstIndex(where: { $0.request.key == request.key }) else {
            throw RunProblem("Missing run.")
        }
        let needed = request.profiles
        let boot = runs[i].waitingForBoot
        if let pressure {
            runs[i].reason = pressure
        } else if simulatorCount + needed.count > limits.parallel {
            runs[i].reason =
                needed.count > limits.parallel
                ? "Raise the simulator limit to two for this run." : "Waiting for simulator capacity."
        } else if runs.contains(where: { $0.phase == .building }) {
            runs[i].reason = "Another build is in progress."
        } else if runs[..<i].contains(where: {
            $0.phase == .queued && ((boot && $0.waitingForBoot) || ($0.waitingUntil ?? .distantPast) > now)
                && ($0.waitingForBoot || !Set($0.request.profiles).isDisjoint(with: needed))
                && $0.request.profiles.count + simulatorCount <= limits.parallel
                && canReserve($0)
        }) {
            runs[i].reason = "An earlier request is waiting for a slot."
        } else if let free = available(needed, preferredDevice: preferredDevice) {
            runs[i].phase = .building
            runs[i].worker = getpid()
            runs[i].device = free.first?.id
            runs[i].companionDevice = free.dropFirst().first?.id
            runs[i].reason = nil
            runs[i].waitingUntil = nil
        } else {
            runs[i].reason =
                needed.count == 2
                ? "Waiting for both matching simulators. Neither is reserved."
                : "No matching simulator is free. Check Simulators."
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

    func resetLock(_ id: UUID) -> String {
        root.appending(component: "\(id.uuidString).reset.lock").path(percentEncoded: false)
    }

    /// A hub process can outlive a failed reset.
    ///
    /// Only an unlocked file proves that the
    /// operation has ended. Older workers have no file, so keep checking their process.
    private func resetStopped(_ id: UUID) -> Bool {
        let descriptor = open(resetLock(id), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_SH | LOCK_NB) == 0
    }

    func read() throws -> RunLedger { try change { $0 } }

    /// A suspended writer must not hang every agent or the dashboard.
    static func lockQueue(_ descriptor: Int32, name: String, timeout: Duration = .seconds(3)) throws {
        let deadline = ContinuousClock.now + timeout
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw RunProblem("Cannot lock \(name).") }
            guard ContinuousClock.now < deadline else {
                throw RunProblem("Timed out waiting for \(name). Retry after the other writer finishes.")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// Writes replace the whole file atomically.
    ///
    /// A cleanup already holding a run lock can recheck saved settings
    /// without waiting on another writer.
    func savedLedger() throws -> RunLedger {
        let file = root.appending(path: "pool.json")
        do {
            return try HubPaths.decoder.decode(RunLedger.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return RunLedger()
        }
    }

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
        try Self.lockQueue(lock, name: "the run queue")
        let file = root.appending(path: "pool.json")
        let old = try savedLedger()
        var ledger = old
        ledger.interruptAbandonedVerifications()
        // A dead process cannot vouch for a build or reset. Hold its device and its files
        // for explicit review. A reused PID errs on the side of keeping the reservation.
        for i in ledger.runs.indices {
            let run = ledger.runs[i]
            guard run.phase == .building || run.phase == .resetting, let pid = run.worker, pid > 0 else { continue }
            let exited = kill(pid, 0) != 0 && errno == ESRCH
            guard exited || (run.phase == .resetting && resetStopped(run.id)) else { continue }
            ledger.runs[i].phase = .isolated
            ledger.runs[i].worker = nil
            ledger.runs[i].keepBuild = true
            if run.phase == .building { ledger.runs[i].buildError = "The worker stopped unexpectedly." }
            ledger.runs[i].reason = "The worker stopped. Check that Xcode stopped before retrying the reset."
        }
        let result = try edit(&ledger)
        if old.limits.simlessBuilds != ledger.limits.simlessBuilds
            || old.limits.simlessHosts != ledger.limits.simlessHosts
        {
            try publishSimlessLimits(ledger.limits) {
                try HubPaths.encoder.encode(ledger).write(to: file, options: .atomic)
            }
        } else if ledger != old {
            try HubPaths.encoder.encode(ledger).write(to: file, options: .atomic)
        }
        if ledger != old {
            if ledger.runs.contains(where: \.waitingForBoot),
                old.limits != ledger.limits || old.devices != ledger.devices
                    || old.runs.map(\.phase) != ledger.runs.map(\.phase)
            {
                notify_post(RunMonitor.bootQueueChanged)
            }
        }
        return result
    }
}
#endif
