#if os(macOS)
import Foundation

extension RunStore {
    func cancel(_ id: UUID) throws -> SimulatorRun {
        try change { ledger in
            let i = try ledger.index(id)
            guard ledger.runs[i].phase == .queued else { throw RunProblem("Only a queued request can be cancelled.") }
            ledger.runs[i].phase = .cancelled
            ledger.runs[i].waitingUntil = nil
            ledger.runs[i].reason = nil
            return ledger.runs[i]
        }
    }

    /// Retry a queued request without starting another worker for the same key.
    func request(_ job: RunRequest, wait: TimeInterval) throws -> SimulatorRun {
        let xcode = RunXcode(store: self)
        if let old = try read().runs.first(where: { $0.request.key == job.key }) {
            guard old.request == job else { throw RunProblem("That request ID already has a different job.") }
            if old.phase != .queued { return old }
        }
        try xcode.validate(job.profile)
        let deadline = ContinuousClock.now + .seconds(wait)
        while true {
            try relieveDisk()
            let cpu = Self.cpuLoad()
            let disk = freeGB()
            let memory = memoryWarning
            let (run, device) = try change { ledger -> (SimulatorRun, ManagedSimulator?) in
                let held = ledger.runs.contains { $0.request.key == job.key && $0.phase != .queued }
                let pressure = ledger.limits.pauseReason(free: disk, cpu: cpu, memory: memory)
                let next = try ledger.claim(job, pressure: pressure)
                if next.phase == .queued {
                    let i = try ledger.index(next.id)
                    ledger.runs[i].waitingUntil = ContinuousClock.now < deadline ? .now.addingTimeInterval(6) : nil
                    return (ledger.runs[i], nil)
                }
                let acquired = !held && next.phase == .building
                return (next, acquired ? ledger.devices.first(where: { $0.id == next.device }) : nil)
            }
            if let device {
                var booted = false
                let bundle: String
                do {
                    try prepare(run.id)
                    bundle = try xcode.buildAndLaunch(run, on: device, booted: &booted)
                } catch {
                    // Never shut down a device started outside the reservation. A build may
                    // fail before Redline boots it, or another tool may have taken it.
                    let failure = error.localizedDescription
                    return try release(run.id, phase: .building, failed: failure) { owned, id in
                        if !booted {
                            guard try xcode.inventory().ready(owned) else {
                                throw RunProblem("This simulator may be in use outside Redline.")
                            }
                        }
                        try xcode.reset(owned, run: id)
                    }
                }
                return try change { ledger in
                    let i = try ledger.index(run.id)
                    guard ledger.runs[i].phase == .building, ledger.runs[i].device == device.id
                    else { throw RunProblem("The reservation changed.") }
                    ledger.runs[i].bundle = bundle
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
    /// A second finish, including one from an older
    /// run on this device, cannot reset an agent's current reservation.
    func release(
        _ id: UUID,
        phase: SimulatorRun.Phase,
        failed: String? = nil,
        reset: (ManagedSimulator, UUID) throws -> Void
    ) throws -> SimulatorRun {
        let device = try change { ledger in
            let i = try ledger.index(id)
            guard ledger.runs[i].phase == phase,
                let device = ledger.devices.first(where: { $0.id == ledger.runs[i].device }),
                ledger.occupant(device.id)?.id == id
            else { throw RunProblem("This run no longer owns that reservation.") }
            ledger.runs[i].phase = .resetting
            ledger.runs[i].worker = getpid()
            ledger.runs[i].reason = nil
            if let failed { ledger.runs[i].buildError = failed }
            return device
        }
        var problem: String?
        for _ in 0..<2 {
            do {
                try reset(device, id)
                problem = nil
                break
            } catch {
                problem = error.localizedDescription
            }
        }
        let stamp = problem == nil ? try? FileStamp.output(build(id)) : nil
        let shouldRemove = try change { ledger in
            let i = try ledger.index(id)
            guard ledger.runs[i].phase == .resetting, ledger.runs[i].device == device.id
            else { throw RunProblem("The reset no longer owns the reservation.") }
            ledger.runs[i].worker = nil
            if let problem {
                ledger.runs[i].phase = .isolated
                ledger.runs[i].reason = problem
                return false
            }
            ledger.runs[i].phase = ledger.runs[i].buildError == nil ? .finished : .failed
            ledger.runs[i].released = .now
            ledger.runs[i].build = stamp
            return ledger.limits.cleanReleased && !ledger.runs[i].keepBuild && stamp != nil
        }
        if shouldRemove { try? removeBuild(id, trigger: .release) }
        let ledger = try read()
        return ledger.runs[try ledger.index(id)]
    }
}
#endif
