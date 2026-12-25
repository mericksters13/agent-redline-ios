#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct VerificationActivityTests {
    private let temp = TemporaryFolder("VerificationActivity")
    private var store: RunStore { RunStore(HubPaths(root: temp.url)) }

    private func request(_ args: [String]) throws -> VerificationRequest {
        try FileManager.default.createDirectory(
            at: temp.url.appending(component: "Demo.xcodeproj"),
            withIntermediateDirectories: true
        )
        let config = #"{"project":"Demo.xcodeproj","scheme":"Demo","testTarget":"DemoTests","device":"iphone"}"#
        try Data(config.utf8).write(to: temp.url.appending(component: ".simless.json"))
        return try VerificationRequest(args, directory: temp.url)
    }

    @Test func fallbackUpdatesOneRowAndKeepsTheReason() throws {
        let job = try request(["test", "DemoTests/Parser", "--wait", "0"])
        var running: VerificationActivity?
        let result = try VerificationCommand.route(
            job,
            store: store,
            report: { _ in },
            attempt: { candidate, started in
                if candidate == .simless { return .busy }
                started()
                running = try store.read().verifications?.first
                return .completed(0)
            }
        )
        #expect(result == 0)
        #expect(running?.status == "Running")
        #expect(running?.worker == getpid())
        #expect(running?.reason == "Simless is busy.")
        let rows = try store.read().verifications
        #expect(rows?.count == 1)
        let row = try #require(rows?.first)
        #expect(row.id == running?.id && row.reason == running?.reason)
        #expect(row.title == "Parser tests")
        #expect(row.destination == "Simulator")
        #expect(row.status == "Passed")
        #expect(row.worker == nil)
    }

    @Test func reverseFallbackStoresOnlySafeInformation() throws {
        let job = try request(["render", "Welcome", "--png", "private-name.png", "--prefer", "simulator"])
        let result = try VerificationCommand.route(
            job,
            store: store,
            report: { _ in },
            attempt: { candidate, started in
                if candidate == .simulator { return .unavailable("An error at /private/path") }
                started()
                return .completed(23)
            }
        )
        #expect(result == 23)
        let row = try #require(try store.read().verifications?.first)
        #expect(row.title == "Welcome screenshot")
        #expect(row.destination == "Simless")
        #expect(row.reason == "No simulator is available.")
        #expect(row.status == "Failed")
        #expect(row.worker == nil)
        let other = try request(["render", "path/to/fixture", "--png", "out.png"])
        #expect(!other.activityTitle.contains("path"))
        let native = try request(["simless", "reload", "Secret.swift"])
        #expect(!native.activityTitle.contains("Secret"))
    }

    @Test func waitingHasNoReservationAndResumesWithTheSameID() throws {
        let job = try request(["test", "DemoTests/Parser", "--wait", "5"])
        var attempts = 0
        var waiting: VerificationActivity?
        _ = try VerificationCommand.route(
            job,
            store: store,
            report: { _ in },
            attempt: { _, started in
                attempts += 1
                if attempts <= 2 { return .busy }
                waiting = try store.read().verifications?.first
                started()
                return .completed(0)
            }
        )
        #expect(waiting?.status == "Waiting")
        #expect(waiting?.destination == nil)
        #expect(waiting?.reason == "Both destinations are busy.")
        let done = try #require(try store.read().verifications?.first)
        #expect(done.id == waiting?.id)
        #expect(done.status == "Passed")
        #expect(done.destination == "Simless")
    }

    @Test func safePoolReasonsExplainFallbackWithoutRepeatingTheSuiteSuffix() throws {
        let job = try request(["test", "DemoTests/HostEnvironmentTests/testOne", "--prefer", "simulator"])
        for message in [
            "CPU use reached the 10% limit.", "CPU use reached the 85% limit.", "CPU use reached the 100% limit.",
            "macOS reported memory pressure.", "Another build is in progress.", "Cannot check CPU use.",
        ] {
            _ = try VerificationCommand.route(
                job,
                store: store,
                report: { _ in },
                attempt: { candidate, started in
                    if candidate == .simulator { return .waiting(message) }
                    started()
                    return .completed(0)
                }
            )
            let row = try #require(try store.read().verifications?.first)
            #expect(row.title == "HostEnvironmentTests")
            #expect(row.destination == "Simless")
            #expect(row.reason == message)
        }
    }

    @Test func bothBusyPreservesSafePoolDetailAndDropsArbitraryToolOutput() throws {
        let job = try request(["test", "DemoTests/Parser", "--wait", "0"])
        let result = try VerificationCommand.route(
            job,
            store: store,
            report: { _ in },
            attempt: { candidate, _ in
                candidate == .simless ? .busy : .waiting("Another build is in progress.")
            }
        )
        #expect(result == 75)
        let row = try #require(try store.read().verifications?.first)
        #expect(row.reason == "Simless is busy. Another build is in progress.")
        let pool = VerificationRequest.Destination.simulator
        for privateDetail in [
            "CPU use reached the 85% limit. /private/path", "CPU use reached the 101% limit.",
            "CPU use reached the 85% limit.\n", "Another build is in progress. Details: file",
            "macOS reported memory pressure. /tmp/report",
        ] {
            #expect(pool.waitingMessage(privateDetail) == pool.busyMessage)
        }
        #expect(pool.waitingMessage("Waiting for simulator capacity.") == "The simulator limit was reached.")
        #expect(
            pool.waitingMessage("No matching managed simulator is idle and ready.") == "No matching simulator is ready."
        )
    }

    @Test func failuresTimeoutsAndUnavailableChecksRemainDistinct() throws {
        let job = try request(["test", "DemoTests/Parser", "--wait", "0"])
        let result = try VerificationCommand.route(job, store: store, report: { _ in }, attempt: { _, _ in .busy })
        #expect(result == 75)
        #expect(throws: RunProblem.self) {
            try VerificationCommand.route(
                job,
                store: store,
                report: { _ in },
                attempt: { _, _ in .unavailable("Missing") }
            )
        }
        #expect(throws: RunProblem.self) {
            try VerificationCommand.route(
                job,
                store: store,
                report: { _ in },
                attempt: { _, started in
                    started()
                    throw RunProblem("A test failed.")
                }
            )
        }
        let rows = try #require(try store.read().verifications)
        #expect(rows.map(\.status) == ["Failed", "Unavailable", "Timed out"])
        #expect(rows.allSatisfy { $0.worker == nil })
        #expect(rows.dropFirst().allSatisfy { $0.destination == nil })
    }

    @Test func deadWorkersStopShowingAsActiveAndHistoryIsBounded() throws {
        try store.change { ledger in
            for label in ["Running", "Waiting"] {
                ledger.recordVerification(
                    VerificationActivity(
                        id: UUID(),
                        title: "Test",
                        destination: nil,
                        reason: "",
                        status: label,
                        date: .now,
                        worker: Int32.max
                    )
                )
            }
        }
        var ledger = try store.read()
        #expect(ledger.verifications?.map(\.status) == ["Interrupted", "Interrupted"])
        let owner = UUID()
        ledger.recordVerification(
            VerificationActivity(
                id: owner,
                title: "Active",
                destination: "Simless",
                reason: "",
                status: "Running",
                date: .now,
                worker: getpid()
            )
        )
        let max = VerificationActivity.maximumCount
        for number in 1...max {
            ledger.recordVerification(
                VerificationActivity(
                    id: UUID(),
                    title: "Test \(number)",
                    destination: "Simulator",
                    reason: "",
                    status: "Passed",
                    date: .now
                )
            )
        }
        #expect(ledger.verifications?.count == max)
        #expect(ledger.verifications?.first?.title == "Test \(max)")
        #expect(ledger.verifications?.last?.id == owner)
    }

    @Test func aBrokenHistoryStoreCannotChangeTheResult() throws {
        let job = try request(["test", "DemoTests/Parser", "--wait", "0"])
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: store.root.appending(component: "pool.json"))
        let result = try VerificationCommand.route(
            job,
            store: store,
            report: { _ in },
            attempt: { _, started in
                started()
                return .completed(23)
            }
        )
        #expect(result == 23)
    }
}
#endif
