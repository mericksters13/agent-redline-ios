#if os(macOS)
import Foundation

extension SessionLog {
    func ownsBoot(_ run: SimulatorRun) -> Bool {
        guard let owner = sessions.first(where: { $0.id == run.trackingSession }) else { return false }
        return links[owner.agent]?.id == owner.link && !owner.ended && !owner.interrupted
            && owner.activity?.interrupted != true
    }
}

extension SimulatorRun {
    func matchesBoot(_ device: ManagedSimulator) -> Bool {
        if let requestedDevice { return requestedDevice == device.id && request.profile == device.profile }
        if requestedAnyPhone == true { return device.profile.type.hasPrefix("iPhone-") }
        return request.profile == device.profile
    }
}

extension RunLedger {
    mutating func cancelBoots(for owner: UUID) {
        for i in runs.indices where runs[i].waitingForBoot && runs[i].trackingSession == owner {
            runs[i].phase = .cancelled
            runs[i].waitingUntil = nil
            runs[i].reason = nil
        }
    }

    /// Save the reservation under the pool lock before the app leaves it to start Xcode.
    mutating func nextBoot(log: SessionLog, cpu: Int?, memory: Bool) throws -> (
        SimulatorRun, ManagedSimulator
    )? {
        for i in runs.indices where runs[i].waitingForBoot {
            let run = runs[i]
            guard log.ownsBoot(run) else {
                runs[i].phase = .cancelled
                runs[i].waitingUntil = nil
                runs[i].reason = nil
                continue
            }
            let candidates = devices.filter(run.matchesBoot)
            guard !candidates.isEmpty else {
                runs[i].phase = .cancelled
                runs[i].waitingUntil = nil
                runs[i].reason = "The requested simulator is no longer in the pool."
                continue
            }
            guard simulatorCount < limits.parallel, !runs.contains(where: { $0.phase == .building }) else { continue }
            let pressure = limits.pauseReason(cpu: cpu, memory: memory)
            // Keep the original queue entry when a different iPhone becomes available.
            if let free = candidates.first(where: { occupant($0.id) == nil }), free.profile != run.request.profile {
                runs[i].request.profile = free.profile
                runs[i].request.task = "Open " + free.profile.modelName
            }
            let acquired = try claim(runs[i].request, pressure: pressure, preferredDevice: run.requestedDevice)
            guard acquired.phase == .building else { continue }
            let devices = try reservation(run.id, phase: .building)
            guard devices.count == 1, let device = devices.first else { throw RunProblem("Invalid simulator start.") }
            return (acquired, device)
        }
        return nil
    }
}

extension RunStore {
    /// The app only starts queued simulator boots.
    ///
    /// Project builds still belong to their CLI caller.
    func startWaitingBoot() throws {
        // The hub checks the queue every ten seconds. If it closes, CLI checks
        // can proceed without waiting for a boot that nobody can start.
        let ready = try change { ledger in
            guard ledger.runs.contains(where: \.waitingForBoot) else { return false }
            let until = Date.now.addingTimeInterval(15)
            for i in ledger.runs.indices where ledger.runs[i].waitingForBoot {
                ledger.runs[i].waitingUntil = until
            }
            return ledger.simulatorCount < ledger.limits.parallel
                && !ledger.runs.contains(where: { $0.phase == .building })
        }
        guard ready else { return }
        let cpu = Self.cpuLoad()
        let next = try change { ledger in
            try ledger.nextBoot(log: activeSessions(), cpu: cpu, memory: memoryWarning)
        }
        if let (run, device) = next {
            _ = try completeBoot(run, device: device, start: true, cpu: cpu)
        }
    }
}
#endif
