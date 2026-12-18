#if os(macOS)
import Foundation

extension SessionLog {
    func ownsBoot(_ run: SimulatorRun) -> Bool {
        guard let owner = sessions.first(where: { $0.id == run.trackingSession }) else { return false }
        return links[owner.agent]?.id == owner.link && !owner.ended && !owner.interrupted
    }
}

extension RunLedger {
    mutating func cancelBoots(for owner: UUID) {
        for i in runs.indices where runs[i].waitingForBoot && runs[i].trackingSession == owner {
            runs[i].phase = .cancelled
            runs[i].reason = nil
        }
    }

    /// Save the reservation under the pool lock before the app leaves it to start Xcode.
    mutating func nextBoot(log: SessionLog, free: Int?, cpu: Int?, memory: Bool) throws -> (
        SimulatorRun, ManagedSimulator
    )? {
        for i in runs.indices where runs[i].waitingForBoot {
            let run = runs[i]
            guard log.ownsBoot(run) else {
                runs[i].phase = .cancelled
                runs[i].reason = nil
                continue
            }
            guard
                devices.contains(where: {
                    (run.requestedDevice == nil || run.requestedDevice == $0.id) && $0.profile == run.request.profile
                })
            else {
                runs[i].phase = .cancelled
                runs[i].reason = "The requested simulator is no longer in the pool."
                continue
            }
            guard simulatorCount < limits.parallel, !runs.contains(where: { $0.phase == .building }) else { continue }
            let pressure = limits.pauseReason(free: free, cpu: cpu, memory: memory)
            let acquired = try claim(run.request, pressure: pressure, preferredDevice: run.requestedDevice)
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
        let snapshot = try read()
        guard snapshot.runs.contains(where: \.waitingForBoot),
            snapshot.simulatorCount < snapshot.limits.parallel,
            !snapshot.runs.contains(where: { $0.phase == .building })
        else { return }
        let cpu = Self.cpuLoad()
        let next = try change { ledger in
            try ledger.nextBoot(log: activeSessions(), free: freeGB(), cpu: cpu, memory: memoryWarning)
        }
        if let (run, device) = next {
            _ = try completeBoot(run, device: device, start: true, cpu: cpu)
        }
    }
}
#endif
