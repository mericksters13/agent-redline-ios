#if os(macOS)
import Foundation

/// Keep intermediate edits, such as the first digit of a CPU percentage, out of the saved limits.
struct RunLimitDraft {
    struct Entry {
        var text: String
        let range: ClosedRange<Int>

        var value: Int? {
            let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard digits.allSatisfy({ $0.isNumber }), let number = Int(digits), range.contains(number)
            else { return nil }
            return number
        }

        mutating func adjust(by step: Int) {
            guard let value else { return }
            text = String(min(range.upperBound, max(range.lowerBound, value + step)))
        }
    }

    var parallel: Entry
    var simlessBuilds: Entry
    var simlessHosts: Entry
    var minimumGB: Entry
    var cpuPercent: Entry

    init(_ limits: RunLimits) {
        parallel = Entry(text: String(limits.parallel), range: 1...4)
        simlessBuilds = Entry(text: String(limits.simlessBuilds), range: RunLimits.simlessRange)
        simlessHosts = Entry(text: String(limits.simlessHosts), range: RunLimits.simlessRange)
        minimumGB = Entry(text: String(limits.minimumGB), range: 1...1000)
        cpuPercent = Entry(text: String(limits.cpuPercent), range: 10...100)
    }

    func applying(to limits: RunLimits) -> RunLimits? {
        guard let slots = parallel.value, let builds = simlessBuilds.value, let hosts = simlessHosts.value,
            let space = minimumGB.value, let cpu = cpuPercent.value
        else { return nil }
        var updated = limits
        updated.parallel = slots
        updated.simlessBuilds = builds
        updated.simlessHosts = hosts
        updated.minimumGB = space
        updated.cpuPercent = cpu
        return updated
    }
}
#endif
