#if os(macOS)
import Darwin
import Foundation

extension RunStore {
    func cancel(_ id: UUID) throws -> SimulatorRun {
        let cancelled = try change { ledger in
            let i = try ledger.index(id)
            guard ledger.runs[i].phase == .queued else { throw RunProblem("Only a queued request can be cancelled.") }
            ledger.runs[i].phase = .cancelled
            ledger.runs[i].waitingUntil = nil
            ledger.runs[i].reason = nil
            return ledger.runs[i]
        }
        if let owner = cancelled.trackingSession { try? resumeCleanup(for: owner) }
        return cancelled
    }

    /// Retry a queued request without starting another worker for the same key.
    func request(_ job: RunRequest, wait: TimeInterval) throws -> SimulatorRun {
        let xcode = RunXcode(store: self)
        if let old = try read().runs.first(where: { $0.request.key == job.key }) {
            guard old.sessionBoot != true else { throw RunProblem("Redline manages this simulator start.") }
            guard old.request == job else { throw RunProblem("That request ID already has a different job.") }
            if old.phase != .queued { return old }
        }
        try job.validateCombination()
        let installed = try xcode.inventory().profiles
        guard job.profiles.allSatisfy(installed.contains) else {
            throw RunProblem("Choose installed model and runtime combinations from redline sim catalog.")
        }
        let deadline = ContinuousClock.now + .seconds(wait)
        while true {
            // Cleanup is optional. A failed cleanup must not prevent a build.
            try? relieveDisk()
            let cpu = Self.cpuLoad()
            let memory = memoryWarning
            let (run, devices) = try change { ledger -> (SimulatorRun, [ManagedSimulator]?) in
                guard !ledger.runs.contains(where: { $0.request.key == job.key && $0.sessionBoot == true }) else {
                    throw RunProblem("Redline manages this simulator start.")
                }
                let held = ledger.runs.contains { $0.request.key == job.key && $0.phase != .queued }
                let pressure = ledger.limits.pauseReason(cpu: cpu, memory: memory)
                let fresh = !ledger.runs.contains { $0.request.key == job.key }
                var next = try ledger.claim(job, pressure: pressure)
                if fresh, let log = try? activeSessions(), let owner = log.current(ProcessInfo.processInfo.environment),
                    !log.sessions[owner].pending.isEmpty
                {
                    next.trackingSession = log.sessions[owner].id
                    ledger.runs[try ledger.index(next.id)] = next
                }
                if next.phase == .queued {
                    let i = try ledger.index(next.id)
                    ledger.runs[i].waitingUntil = ContinuousClock.now < deadline ? .now.addingTimeInterval(6) : nil
                    return (ledger.runs[i], nil)
                }
                let acquired = !held && next.phase == .building
                return (next, acquired ? try ledger.reservation(next.id, phase: .building) : nil)
            }
            if let devices {
                var booted = Set<UUID>()
                let bundles: [String]
                do {
                    try prepare(run.id)
                    bundles = try xcode.buildAndLaunch(run, on: devices, booted: &booted)
                } catch let failure as RunXcode.PairingFailure {
                    return try change { ledger in
                        let i = try ledger.index(run.id)
                        guard try ledger.reservation(run.id, phase: .building) == devices else {
                            throw RunProblem("The reservation changed.")
                        }
                        ledger.runs[i].worker = nil
                        ledger.runs[i].phase = .isolated
                        ledger.runs[i].buildError = "Xcode could not pair the requested models and runtimes."
                        ledger.runs[i].reason = failure.localizedDescription
                        return ledger.runs[i]
                    }
                } catch {
                    // Never shut down a device started outside the reservation. A build may
                    // fail before Redline boots it, or another tool may have taken it.
                    let failure = error.localizedDescription
                    return try release(run.id, phase: .building, failed: failure) { owned, id in
                        let state = try xcode.inventory()
                        for member in owned where !booted.contains(member.id) {
                            guard try state.ready(member) else {
                                throw RunProblem("This simulator may be in use outside Redline.")
                            }
                        }
                        try xcode.reset(owned, run: id)
                    }
                }
                return try change { ledger in
                    let i = try ledger.index(run.id)
                    guard try ledger.reservation(run.id, phase: .building) == devices, bundles.count == devices.count
                    else { throw RunProblem("The reservation changed.") }
                    ledger.runs[i].bundle = bundles.first
                    ledger.runs[i].companionBundle = bundles.dropFirst().first
                    ledger.runs[i].phase = .running
                    ledger.runs[i].worker = nil
                    return ledger.runs[i]
                }
            }
            guard run.phase == .queued, ContinuousClock.now < deadline else { return run }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    func finish(_ id: UUID, retry: Bool = false) throws -> SimulatorRun {
        try release(id, phase: retry ? .isolated : .running, reset: RunXcode(store: self).reset)
    }

    /// Reserve the reset before leaving the lock.
    ///
    /// A stale finish cannot reset a device in a newer reservation.
    func release(
        _ id: UUID,
        phase: SimulatorRun.Phase,
        failed: String? = nil,
        automatic: Bool = false,
        idleAt: Date? = nil,
        reset: ([ManagedSimulator], UUID) throws -> Void
    ) throws -> SimulatorRun {
        // Hold a separate lock until the final ledger write succeeds. If that write fails,
        // leave the unlocked file so another client can detect the interruption and offer retry.
        let path = resetLock(id)
        var descriptor: Int32 = -1
        defer { if descriptor >= 0 { close(descriptor) } }
        let devices = try change { ledger in
            let i = try ledger.index(id)
            let owned = try ledger.reservation(id, phase: phase)
            if automatic, try !canReleaseBoot(ledger.runs[i], log: activeSessions(), idleAt: idleAt) {
                throw RunProblem("This session has not released its simulator.")
            }
            descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                throw RunProblem("Cannot lock the simulator reset.")
            }
            ledger.runs[i].phase = .resetting
            ledger.runs[i].worker = getpid()
            ledger.runs[i].reason = nil
            if let failed { ledger.runs[i].buildError = failed }
            return owned
        }
        var problem: String?
        for _ in 0..<2 {
            do {
                try reset(devices, id)
                problem = nil
                break
            } catch {
                problem = error.localizedDescription
            }
        }
        var stamp: FileStamp?
        var cleanupReason: String?
        if problem == nil {
            do {
                try checkFolder(id)
                stamp = try FileStamp.output(build(id))
            } catch {
                cleanupReason = "Cleanup skipped. " + error.localizedDescription
            }
        }
        let (shouldRemove, owner) = try change { ledger -> (Bool, UUID?) in
            let i = try ledger.index(id)
            guard try ledger.reservation(id, phase: .resetting).map(\.id) == devices.map(\.id)
            else { throw RunProblem("The reset no longer owns the reservation.") }
            ledger.runs[i].worker = nil
            if let problem {
                ledger.runs[i].phase = .isolated
                ledger.runs[i].reason = problem
                return (false, nil)
            }
            ledger.runs[i].phase = ledger.runs[i].buildError == nil ? .finished : .failed
            ledger.runs[i].released = .now
            ledger.runs[i].build = stamp
            ledger.runs[i].reason = cleanupReason
            return (
                ledger.limits.cleanReleased && !ledger.runs[i].keepBuild && stamp != nil, ledger.runs[i].trackingSession
            )
        }
        unlink(path)
        if let owner {
            try? resumeCleanup(for: owner)
        }
        if shouldRemove { try? removeBuild(id, trigger: .release) }
        let ledger = try read()
        return ledger.runs[try ledger.index(id)]
    }
}
#endif
