#if os(macOS)
import Darwin
import Foundation
import notify

extension RunLimits {
    func pauseReason(free: Int?, cpu: Int?, memory: Bool) -> String? {
        guard let free else { return "Cannot check free disk space." }
        if belowMinimum(free) { return "Below the \(minimumGB) GB disk minimum." }
        if memory { return "macOS reported memory pressure." }
        guard let cpu else { return "Cannot check CPU use." }
        if cpu >= cpuPercent { return "CPU use reached the \(cpuPercent)% limit." }
        return nil
    }
}

extension RunStore {
    typealias CPUTicks = (busy: UInt64, total: UInt64)

    static func ticks() -> CPUTicks? {
        var stats = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = stats.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        return (busy, busy + UInt64(idle))
    }

    /// One second of host activity immediately before admission.
    ///
    /// Never suspend an active run.
    static func cpuLoad() -> Int? {
        guard let before = ticks() else { return nil }
        Thread.sleep(forTimeInterval: 1)
        return cpuPercent(since: before)
    }

    static func cpuPercent(since before: CPUTicks) -> Int? {
        guard let after = ticks(), after.total > before.total, after.busy >= before.busy else { return nil }
        return Int(100 * (after.busy - before.busy) / (after.total - before.total))
    }

    var memoryWarning: Bool {
        let paths = HubPaths(root: root.deletingLastPathComponent())
        guard let pid = HubProcess.running(paths) else { return false }
        return (try? String(contentsOf: paths.hub.appending(path: "memory-warning"), encoding: .utf8)) == String(pid)
    }
}

/// The hub receives live macOS warnings and checks the disk once a minute on a utility queue.
///
/// The CLI also checks the disk before admitting work, including when the hub is closed.
final class RunMonitor {
    static let bootQueueChanged = "com.agentredline.hub.bootQueueChanged"
    private var notification: Int32 = -1
    private let boots: DispatchSourceTimer
    private let timer: DispatchSourceTimer
    private let pressure: DispatchSourceMemoryPressure

    init(_ paths: HubPaths) {
        let queue = DispatchQueue(label: "Redline.runs", qos: .utility)
        let marker = paths.hub.appending(path: "memory-warning")
        timer = DispatchSource.makeTimerSource(queue: queue)
        let boots = DispatchSource.makeTimerSource(queue: queue)
        self.boots = boots
        pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            if pressure.data.contains(.normal) {
                try? FileManager.default.removeItem(at: marker)
            } else {
                try? Data(String(getpid()).utf8).write(to: marker, options: .atomic)
            }
        }
        pressure.resume()
        // Pool changes wake the app across CLI processes. Only retry while a slot is available.
        boots.setEventHandler { [weak self] in
            let store = RunStore(paths)
            guard let self, !self.boots.isCancelled, FileManager.default.fileExists(atPath: store.root.path) else {
                return
            }
            try? store.startWaitingBoot()
            if let state = try? store.read(), state.runs.contains(where: \.waitingForBoot),
                state.simulatorCount < state.limits.parallel
            {
                self.boots.schedule(deadline: .now() + 10, leeway: .seconds(1))
            }
        }
        notify_register_dispatch(Self.bootQueueChanged, &notification, queue) { _ in
            boots.schedule(deadline: .now() + .milliseconds(100))
        }
        boots.schedule(deadline: .now())
        boots.resume()
        queue.async {
            let store = RunStore(paths)
            guard FileManager.default.fileExists(atPath: store.root.path) else { return }
            try? store.changeSessions { log, _ in
                for agent in Agent.allCases {
                    guard let link = log.links[agent.rawValue] else { continue }
                    try? link.upgradeSimulatorMatcher(
                        agent,
                        file: link.settingsFile(for: agent)
                    )
                }
            }
        }
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
        timer.setEventHandler {
            let store = RunStore(paths)
            if FileManager.default.fileExists(atPath: store.root.path) {
                try? store.finishSessionBoots()
                boots.schedule(deadline: .now())
                try? store.relieveDisk()
            }
        }
        timer.resume()
    }

    func stop() {
        if notification >= 0 { notify_cancel(notification) }
        boots.cancel()
        pressure.cancel()
        timer.cancel()
    }
}
#endif
