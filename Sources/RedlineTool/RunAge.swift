#if os(macOS)
import Foundation

/// Tell SwiftUI when the displayed age changes so run rows need no polling timer.
struct RunAge: DiscreteFormatStyle {
    let since: Date

    func format(_ date: Date) -> String {
        let (count, _, suffix) = age(at: date)
        return count == 0 ? "now" : "\(count)\(suffix)"
    }

    func discreteInput(after date: Date) -> Date? {
        let (count, unit, _) = age(at: date)
        return since.addingTimeInterval(TimeInterval((count + 1) * unit))
    }

    func discreteInput(before date: Date) -> Date? {
        let (count, unit, _) = age(at: date)
        guard count > 0 else { return nil }
        return input(before: since.addingTimeInterval(TimeInterval(count * unit)))
    }

    private func age(at date: Date) -> (count: Int, seconds: Int, suffix: String) {
        let elapsed = max(0, Int(date.timeIntervalSince(since)))
        let (unit, suffix) =
            switch elapsed {
            case ..<3600: (60, "m")
            case ..<86400: (3600, "h")
            case ..<604800: (86400, "d")
            default: (604800, "w")
            }
        return (elapsed / unit, unit, suffix)
    }
}
#endif
