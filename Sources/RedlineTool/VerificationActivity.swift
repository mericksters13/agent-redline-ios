#if os(macOS)
import Darwin
import Foundation

/// One row follows the check across attempts, including a change of destination.
struct VerificationActivity: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let destination: String?
    let reason: String
    var status: String
    let date: Date
    var worker: Int32?

    static let maximumCount = 40
}

extension VerificationRequest.Destination {
    var displayName: String { self == .simless ? "Simless" : "Simulator" }
    var busyMessage: String { self == .simless ? "Simless is busy." : "The simulator pool is busy." }
    var unavailableMessage: String {
        self == .simless ? "Simless is unavailable." : "No simulator is available."
    }

    /// Keep only admission messages whose complete content is known.
    func waitingMessage(_ reason: String) -> String {
        guard self == .simulator else { return busyMessage }
        switch reason {
        case "macOS reported memory pressure.", "Cannot check CPU use.", "Another build is in progress.",
            "An earlier request is waiting for a slot.", "The reserved simulator did not finish starting.":
            return reason
        case "Waiting for simulator capacity.": return "The simulator limit was reached."
        case "No matching managed simulator is idle and ready.", "No matching simulator is free. Check Simulators.":
            return "No matching simulator is ready."
        default:
            if reason.wholeMatch(of: /CPU use reached the (?:[1-9][0-9]|100)% limit\./) != nil {
                return reason
            }
            return busyMessage
        }
    }
}

extension VerificationRequest {
    /// Do not copy a command, file path or arbitrary tool output into the dashboard.
    var activityTitle: String {
        if let fixture = render?.fixture {
            guard fixture.count <= 64, fixture.allSatisfy({ $0.isLetter || $0.isNumber || " _.-".contains($0) })
            else { return "Screen capture" }
            return "\(fixture) screenshot"
        }
        if let first = tests.first {
            guard tests.count == 1 else { return "Selected tests" }
            let parts = first.split(separator: "/")
            let name = parts.count > 1 ? parts[1] : parts[0]
            guard name.count <= 64 else { return "Selected tests" }
            return name.hasSuffix("Tests") ? String(name) : "\(name) tests"
        }
        switch native.first {
        case "up": return "Start Simless"
        case "down": return "Stop Simless"
        case "reload": return "Reload changes"
        case "act": return "Screen interaction"
        case "render": return "Screen capture"
        default: return "Simless tests"
        }
    }
}

extension RunLedger {
    mutating func recordVerification(_ activity: VerificationActivity) {
        var rows = verifications ?? []
        rows.removeAll { $0.id == activity.id }
        rows.insert(activity, at: 0)
        while rows.count > VerificationActivity.maximumCount {
            // Keep active checks visible when many short jobs finish.
            let oldest = rows.lastIndex { $0.worker == nil } ?? rows.endIndex - 1
            rows.remove(at: oldest)
        }
        verifications = rows
    }

    mutating func interruptAbandonedVerifications() {
        guard let rows = verifications else { return }
        for (index, row) in rows.enumerated() {
            guard let pid = row.worker, pid <= 0 || (kill(pid, 0) != 0 && errno == ESRCH) else { continue }
            verifications?[index].worker = nil
            verifications?[index].status = "Interrupted"
        }
    }
}
#endif
