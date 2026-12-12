#if os(macOS)
import Foundation

extension RunXcode {
    /// Back up every member before unpairing or erasing the first one.
    ///
    /// Only the outer release transaction publishes availability. An interrupted reset keeps
    /// the entire reservation, including members already erased, out of the queue.
    func reset(_ devices: [ManagedSimulator], run: UUID) throws {
        let ledger = try store.read()
        let pair = ledger.runs[try ledger.index(run)].pairID
        let ids = devices.map(\.id)
        func checkedState() throws -> Inventory {
            guard try store.read().reservation(run, phase: .resetting).map(\.id) == ids else {
                throw RunProblem("The reservation changed.")
            }
            let state = try inventory()
            try state.checkPairs(devices, expected: pair, allowUnpaired: true)
            for device in devices { _ = try state.verified(device) }
            return state
        }
        for device in devices.reversed() {
            let current = try checkedState().verified(device)
            if current.state == "Booted" { try simctl(["shutdown", device.id.uuidString]) }
        }
        let stopped = try checkedState()
        var saved = 0
        for member in devices {
            let current = try stopped.verified(member)
            guard current.state == "Shutdown" else { throw RunProblem("A simulator is still busy.") }
            do {
                saved += try store.saveReports(from: URL(filePath: current.dataPath), run: run, device: member.id)
            } catch {
                throw RunProblem("\(member.profile.label) could not be backed up. \(error.localizedDescription)")
            }
        }
        try store.change { state in
            let i = try state.index(run)
            guard try state.reservation(run, phase: .resetting).map(\.id) == ids else {
                throw RunProblem("The reservation changed.")
            }
            state.runs[i].archivedReports = max(state.runs[i].archivedReports ?? 0, saved)
        }
        let archived = try checkedState()
        for member in devices {
            guard try archived.verified(member).state == "Shutdown" else { throw RunProblem("A simulator restarted.") }
        }
        if let pair, archived.pairs?[pair.uuidString] != nil { try simctl(["unpair", pair.uuidString]) }
        for member in devices.reversed() {
            let before = try checkedState()
            try before.checkPairs(devices, expected: nil)
            guard try before.verified(member).state == "Shutdown" else { throw RunProblem("A simulator restarted.") }
            try simctl(["erase", member.id.uuidString])
        }
        let erased = try checkedState()
        try erased.checkPairs(devices, expected: nil)
        try store.change { state in
            guard try state.reservation(run, phase: .resetting).map(\.id) == ids else {
                throw RunProblem("The reservation changed.")
            }
            for member in devices {
                let current = try erased.verified(member)
                guard current.state == "Shutdown", let i = state.devices.firstIndex(where: { $0.id == member.id })
                else { throw RunProblem("Cannot confirm reset.") }
                state.devices[i].lastUsedAt = current.lastUsedAt
            }
        }
    }
}
#endif
