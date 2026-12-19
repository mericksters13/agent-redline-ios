#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RunAgeTests {
    @Test func labelsAndUpdateTimesUseCompletedUnits() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000.125)
        let age = RunAge(since: start)
        let examples: [(TimeInterval, String, TimeInterval, String)] = [
            (-30, "now", 60, "1m"),
            (0, "now", 60, "1m"),
            (59.99, "now", 60, "1m"),
            (60, "1m", 120, "2m"),
            (600, "10m", 660, "11m"),
            (3599, "59m", 3600, "1h"),
            (3600, "1h", 7200, "2h"),
            (86399, "23h", 86400, "1d"),
            (86400, "1d", 172800, "2d"),
            (604799, "6d", 604800, "1w"),
            (604800, "1w", 1_209_600, "2w"),
        ]
        #expect(age.discreteInput(before: start) == nil)
        for (elapsed, label, next, nextLabel) in examples {
            let date = start.addingTimeInterval(elapsed)
            #expect(age.format(date) == label)
            let update = try #require(age.discreteInput(after: date))
            #expect(update == start.addingTimeInterval(next))
            #expect(age.format(update) == nextLabel)
            let before = try #require(age.discreteInput(before: update))
            #expect(age.format(before) == label)
        }
    }
}
#endif
