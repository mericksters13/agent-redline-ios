#if os(macOS)
import Foundation

extension RunLimits {
    /// Suggest starting limits without changing cleanup preferences.
    func suggested(memoryGB: Int, cores: Int, freeGB: Int?) -> Self {
        var result = self
        let roomy = memoryGB >= 32 && cores >= 10 && (freeGB ?? 0) >= 80
        let standard = memoryGB >= 16 && cores >= 6 && (freeGB ?? 0) >= 35
        result.parallel = roomy ? 3 : (standard ? 2 : 1)
        result.minimumGB = (freeGB ?? 0) >= 100 ? 30 : 20
        result.cpuPercent = cores >= 8 ? 85 : 75
        return result
    }
}

extension RunStore {
    func needsWelcome(_ ledger: RunLedger) -> Bool {
        guard ledger.setupDismissed != true, ledger.setupPending != true, ledger.runs.isEmpty, ledger.devices.isEmpty,
            ledger.limits == RunLimits()
        else { return false }
        let paths = HubPaths(root: root.deletingLastPathComponent())
        let inbox = try? FileManager.default.contentsOfDirectory(atPath: paths.inbox.path)
        return inbox?.isEmpty != false
    }

    /// Exercise the same queue, limits and ownership checks as a run.
    ///
    /// Hold the exclusive
    /// queue lock through release. No simulator operations occur while the lock is held.
    func testReservation(
        _ profile: SimulatorProfile,
        inventory: RunXcode.Inventory,
        free: Int?,
        cpu: Int?,
        memory: Bool
    ) throws -> ManagedSimulator {
        guard inventory.profiles.contains(profile) else {
            throw RunProblem("This runtime is unavailable. Check the installed runtimes in Xcode.")
        }
        let key = UUID().uuidString
        let request = RunRequest(
            key: key,
            session: key,
            agent: "Redline",
            task: "Setup check",
            project: "",
            scheme: "",
            profile: profile
        )
        return try change { ledger in
            let pressure = ledger.limits.pauseReason(free: free, cpu: cpu, memory: memory)
            let run = try ledger.claim(request, pressure: pressure)
            defer { ledger.runs.removeAll { $0.id == run.id } }
            guard run.phase == .building, let device = try ledger.reservation(run.id, phase: .building).first else {
                throw RunProblem(run.reason ?? "The simulator is busy. Try again when it is free.")
            }
            guard try inventory.ready(device) else {
                throw RunProblem("This simulator changed or is in use outside Redline. Check Xcode.")
            }
            try inventory.checkPairs([device], expected: nil)
            return device
        }
    }

    @concurrent func checkReservation(_ profile: SimulatorProfile) async throws -> ManagedSimulator {
        let cpu = Self.cpuLoad()
        let inventory = try RunXcode(store: self).inventory()
        return try testReservation(profile, inventory: inventory, free: freeGB(), cpu: cpu, memory: memoryWarning)
    }

    @concurrent func saveSetupLimits(_ limits: RunLimits, replacing previous: RunLimits) async throws {
        try change { ledger in
            guard ledger.limits == previous else {
                throw RunProblem("The limits changed. Go back and review the current values.")
            }
            ledger.limits = limits
        }
    }

    @concurrent func pauseSetup() async throws {
        try change {
            $0.setupPending = true
            $0.setupDismissed = nil
        }
    }

    /// Check Codex trust outside the queue lock before recording completion.
    @concurrent func completeSetup(
        links: [String: SessionLink],
        device: ManagedSimulator
    ) async throws {
        if let link = links[Agent.codex.rawValue], let issue = CodexHookCheck.check(link) {
            throw RunProblem(issue.guidance(.codex))
        }
        try changeSessions { log, ledger in
            guard !links.isEmpty, log.links == links, ledger.devices.contains(device) else {
                throw RunProblem("Setup changed. Check your connections and simulator again.")
            }
            for (name, link) in links {
                guard let agent = Agent(rawValue: name), link.installed(agent, in: link.settingsFile(for: agent)),
                    ConnectionHealth.activity(link).permitsSetup
                else { throw RunProblem("Check agent permissions before finishing setup.") }
            }
            ledger.setupPending = nil
            ledger.setupDismissed = true
        }
    }
}
#endif
