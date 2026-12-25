#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct VerificationSimulatorTests {
    private let temporary = TemporaryFolder("VerificationSimulatorTests")
    private var store: RunStore { RunStore(HubPaths(root: temporary.url)) }
    private let profile = SimulatorProfile(type: "iPhone-17", runtime: "iOS-26-4")

    private func device(_ model: String = "iPhone-17") -> ManagedSimulator {
        ManagedSimulator(
            id: UUID(),
            name: "Redline " + UUID().uuidString,
            profile: SimulatorProfile(type: model, runtime: profile.runtime)
        )
    }

    private func inventory(
        _ devices: [ManagedSimulator],
        busy: UUID? = nil,
        state: String = "Shutdown",
        lastUsedAt: String? = nil
    ) -> RunXcode.Inventory {
        let type = "com.apple.CoreSimulator.SimDeviceType."
        let runtime = "com.apple.CoreSimulator.SimRuntime." + profile.runtime
        let models = devices.map {
            RunXcode.Inventory.Runtime.Model(
                identifier: type + $0.profile.type,
                productFamily: $0.profile.type.hasPrefix("iPad") ? "iPad" : "iPhone"
            )
        }
        let actual = devices.map {
            RunXcode.Inventory.Device(
                udid: $0.id,
                name: $0.name,
                deviceTypeIdentifier: type + $0.profile.type,
                dataPath: "/devices/\($0.id)/data",
                lastUsedAt: lastUsedAt,
                state: $0.id == busy ? "Booted" : state,
                isAvailable: true
            )
        }
        return RunXcode.Inventory(
            runtimes: [.init(identifier: runtime, isAvailable: true, supportedDeviceTypes: models)],
            devices: [runtime: actual],
            pairs: [:]
        )
    }

    private func job(_ profile: SimulatorProfile) -> RunRequest {
        RunRequest(
            key: UUID().uuidString,
            session: "check",
            agent: "Agent",
            task: "Test",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: profile
        )
    }

    private func reserve() throws -> SimulatorRun {
        try store.change { ledger in
            ledger.devices = [device()]
            return try ledger.claim(job(profile), pressure: nil)
        }
    }

    private func unexpectedInventory() throws -> RunXcode.Inventory {
        Issue.record("Checked for an untouched simulator after booting it.")
        throw RunProblem("Unexpected inventory check.")
    }

    private func fixtureProduct() throws -> RunXcode.Product {
        let folder = temporary.url.appending(path: "Fixture Demo.app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "example.fixture", "UIDeviceFamily": [1], "DTPlatformName": "iphonesimulator",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: folder.appending(path: "Info.plist"))
        return try RunXcode.Product(in: temporary.url, profile: profile)
    }

    @Test func onlyUsesIdleManagedDevicesOfTheRequestedFamily() throws {
        let busy = device()
        let other = device("iPad-Pro")
        let idle = device()
        var ledger = RunLedger(devices: [other, busy, idle])
        let state = inventory(ledger.devices, busy: busy.id)
        let claim = try ledger.claimVerification(
            family: "iphone",
            inventory: state,
            cpu: 0,
            memory: false,
            busy: { _ in Issue.record("Reported a busy pool while a compatible simulator was available.") },
            request: job
        )
        #expect(claim?.1.id == idle.id)
        #expect(claim?.0.device == idle.id)
        #expect(ledger.runs.count == 1)
        #expect(ledger.runs.first?.phase == .building)
    }

    @Test func unavailableFamilyAndMissingDeviceDoNotCreateJobs() {
        let phone = device()
        var ledger = RunLedger(devices: [phone])
        for family in ["iphone", "ipad"] {
            let state = inventory(family == "ipad" ? [phone] : [device()])
            #expect(throws: VerificationSimulatorUnavailable.self) {
                try ledger.claimVerification(family: family, inventory: state, cpu: 0, memory: false, request: job)
            }
        }
        #expect(ledger.runs.isEmpty)
    }

    @Test func skipsUnmanagedPairedAndChangedDevices() throws {
        let paired = device()
        var changed = device()
        changed.lastUsedAt = "earlier"
        let idle = device()
        var ledger = RunLedger(devices: [paired, changed, idle])
        var state = inventory([device()] + ledger.devices)
        state.pairs = [
            UUID().uuidString: .init(phone: .init(udid: paired.id), watch: .init(udid: UUID()), state: "active")
        ]
        let claim = try ledger.claimVerification(
            family: "iphone",
            inventory: state,
            cpu: 0,
            memory: false,
            request: job
        )
        #expect(claim?.1 == idle)
    }

    @Test func failedProbesPreserveTheQueueAndExistingReservations() throws {
        var ledger = RunLedger(devices: [device(), device()])
        let state = inventory(ledger.devices)
        func probe(_ reason: String, cpu: Int? = 0, memory: Bool = false) throws {
            let before = ledger
            var reasons: [String] = []
            let claim = try ledger.claimVerification(
                family: "iphone",
                inventory: state,
                cpu: cpu,
                memory: memory,
                busy: { reasons.append($0) },
                request: job
            )
            #expect(claim?.0 == nil)
            #expect(ledger == before)
            #expect(reasons == [reason])
        }
        try probe("CPU use reached the \(ledger.limits.cpuPercent)% limit.", cpu: 100)
        try probe("Cannot check CPU use.", cpu: nil)
        try probe("macOS reported memory pressure.", memory: true)
        let earlier = job(profile)
        _ = try ledger.claim(earlier, pressure: "Waiting")
        ledger.runs[0].waitingUntil = .distantFuture
        try probe("An earlier request is waiting for a slot.")
        _ = try ledger.claim(earlier, pressure: nil)
        try probe("Another build is in progress.")
        ledger.limits.parallel = 1
        try probe("Waiting for simulator capacity.")
        ledger.runs[0].phase = .running
        ledger.limits.parallel = 2
        ledger.devices.removeLast()
        try probe("No matching managed simulator is idle and ready.")
    }

    @Test func successReleasesExactlyTheOwnedReservation() throws {
        let run = try reserve()
        var resets = 0
        let summary = try store.runVerification(
            run,
            boot: { true },
            execute: { .tests(2) },
            inventory: unexpectedInventory,
            reset: { devices, id in
                #expect(id == run.id)
                #expect(devices.map(\.id) == run.deviceIDs)
                resets += 1
            }
        )
        #expect(summary?.contains(run.id.uuidString) == true)
        #expect(summary?.contains("passed 2 tests") == true)
        #expect(resets == 1)
        #expect(try store.read().runs.first?.phase == .finished)
    }

    @Test func unsuccessfulBootReleasesAnUntouchedDeviceWithoutResettingIt() throws {
        let run = try reserve()
        let devices = try store.read().devices
        let summary = try store.runVerification(
            run,
            boot: { false },
            execute: {
                Issue.record("Tests started after a lost boot race.")
                return .tests(1)
            },
            inventory: { inventory(devices) },
            reset: { _, _ in Issue.record("Reset a simulator without ownership.") }
        )
        #expect(summary == nil)
        let ledger = try store.read()
        #expect(ledger.runs.first?.phase == .failed)
        #expect(ledger.occupant(devices[0].id) == nil)
    }

    @Test(arguments: ["Booting", "Booted", "used", "paired", "missing", "unreadable", "probe"])
    func uncertainBootIsolatesWithoutRunningTestsOrResetting(_ scenario: String) throws {
        let run = try reserve()
        let phone = try #require(try store.read().devices.first)
        #expect(throws: RunProblem.self) {
            try store.runVerification(
                run,
                boot: {
                    if scenario == "probe" { throw VerificationSimulatorUnavailable(reason: "Ineligible destination.") }
                    return false
                },
                execute: {
                    Issue.record("Tests started after a lost boot race.")
                    return .tests(1)
                },
                inventory: {
                    switch scenario {
                    case "missing": return inventory([])
                    case "unreadable": throw RunProblem("Could not list simulators.")
                    case "used": return inventory([phone], lastUsedAt: "changed")
                    case "paired":
                        var state = inventory([phone])
                        state.pairs = [
                            UUID().uuidString: .init(
                                phone: .init(udid: phone.id),
                                watch: .init(udid: UUID()),
                                state: "active"
                            )
                        ]
                        return state
                    case "probe": return inventory([phone], busy: phone.id)
                    default: return inventory([phone], state: scenario)
                    }
                },
                reset: { _, _ in Issue.record("Reset a simulator without ownership.") }
            )
        }
        let ledger = try store.read()
        let isolated = try #require(ledger.occupant(phone.id))
        #expect(isolated.phase == .isolated)
        #expect(isolated.released == nil)
        #expect(isolated.reason != nil)
    }

    @Test func missingDestinationFallsBackButAProjectErrorDoesNot() throws {
        let run = try reserve()
        let phone = try #require(try store.read().devices.first)
        #expect(throws: VerificationSimulatorUnavailable.self) {
            try store.runVerification(
                run,
                boot: {
                    try RunXcode.requireTestDestination(phone) { _ in "Ineligible destinations" }
                    return true
                },
                execute: {
                    Issue.record("Attempted to test on an incompatible simulator.")
                    return .tests(1)
                },
                inventory: { inventory([phone]) },
                reset: { _, _ in Issue.record("Reset an incompatible simulator.") }
            )
        }
        #expect(try store.read().simulatorCount == 0)
        #expect(throws: RunProblem.self) {
            try RunXcode.requireTestDestination(phone) { log in
                if log == "destinations.log" { return "Placeholder" }
                throw RunProblem("Could not load the Xcode project.")
            }
        }
    }

    @Test(arguments: [
        ["ineligible", "pass"], ["ineligible", "ineligible"], ["project error"],
        ["timeout", "pass"], ["timeout", "timeout"], ["ineligible", "timeout"], ["timeout", "ineligible"],
        ["unsafe"], ["reset error"], ["test failure"],
    ])
    func onlySafeProbesAndBootTimeoutsCanTryTheNextDevice(_ attempts: [String]) throws {
        let first = device()
        let second = device("iPhone-17-Pro")
        let devices = [first, second]
        let state = inventory(devices)
        try store.change { $0.devices = devices }
        var probes = [UUID]()
        var resets = [UUID]()
        func verify() throws -> String? {
            try store.verifyCandidates(
                claim: { rejected in
                    try store.change { ledger in
                        try ledger.claimVerification(
                            family: "iphone",
                            inventory: state,
                            cpu: 0,
                            memory: false,
                            excluding: rejected,
                            request: job
                        )
                    }
                },
                check: { run, phone in
                    probes.append(phone.id)
                    let action = try #require(attempts.dropFirst(probes.count - 1).first)
                    return try store.runVerification(
                        run,
                        boot: {
                            try RunXcode.requireTestDestination(phone) { _ in
                                if action == "project error" { throw RunProblem("Could not open project.") }
                                if action == "ineligible" { return "Ineligible destinations" }
                                return "{ platform:iOS Simulator, id:\(phone.id), name:Phone }"
                            }
                            return action != "unsafe"
                        },
                        execute: {
                            if action == "test failure" { throw RunProblem("Test failed.") }
                            return action == "timeout" || action == "reset error" ? nil : .tests(1)
                        },
                        inventory: { action == "unsafe" ? inventory(devices, busy: phone.id) : state },
                        reset: { owned, _ in
                            if action == "reset error" { throw RunProblem("Reset failed.") }
                            resets += owned.map(\.id)
                        }
                    )
                }
            )
        }
        if attempts.last == "pass" {
            #expect(try verify()?.contains("passed 1 test") == true)
        } else if attempts.contains("timeout") {
            #expect(try verify() == nil)
        } else if attempts.last == "ineligible" {
            #expect(throws: VerificationSimulatorUnavailable.self) { try verify() }
        } else {
            #expect(throws: RunProblem.self) { try verify() }
        }
        let expected = zip(devices, attempts).compactMap { phone, action in
            ["pass", "timeout", "test failure"].contains(action) ? phone.id : nil
        }
        #expect(probes == devices.prefix(attempts.count).map(\.id))
        #expect(resets == expected)
        let ledger = try store.read()
        #expect(ledger.simulatorCount == 0)
        #expect(ledger.runs.count == attempts.count)
        #expect((ledger.runs.first?.phase == .isolated) == ["unsafe", "reset error"].contains(attempts[0]))
    }

    @Test func aStalledChildCannotKeepTheBuildSlot() async throws {
        let run = try reserve()
        let store = store
        let log = store.folder(run.id).appending(component: "test.log")
        await offPool {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", "trap '' TERM; exec /bin/sleep 20"]
            let start = ContinuousClock.now
            #expect(throws: RunProblem.self) {
                try store.runVerification(
                    run,
                    boot: { true },
                    execute: {
                        try RunXcode.runBuildProcess(process, output: log, idleLimit: 0.3, grace: 0.3)
                        return .tests(1)
                    },
                    inventory: self.unexpectedInventory,
                    reset: { _, _ in }
                )
            }
            #expect(ContinuousClock.now - start < .seconds(5))
            #expect(!process.isRunning)
            #expect(process.terminationReason == .uncaughtSignal)
        }
        let record = try #require(try store.read().runs.first)
        #expect(record.phase == .failed)
        #expect(record.buildError?.contains("stopped producing output") == true)
        let next = try store.change { try $0.claim(job(profile), pressure: nil) }
        #expect(next.phase == .building)
    }

    @Test func activeLogOutputExtendsTheDeadlineAndNonzeroExitStillFails() async throws {
        try FileManager.default.createDirectory(at: temporary.url, withIntermediateDirectories: true)
        let log = temporary.url.appending(component: "test.log")
        try await offPool {
            let active = Process()
            active.executableURL = URL(filePath: "/bin/sh")
            active.arguments = ["-c", "for n in 1 2 3 4 5 6; do echo progress; sleep 0.2; done"]
            try RunXcode.runBuildProcess(active, output: log, idleLimit: 0.8)
            let failure = Process()
            failure.executableURL = URL(filePath: "/bin/sh")
            failure.arguments = ["-c", "echo failure >&2; exit 4"]
            #expect(throws: RunProblem.self) { try RunXcode.runBuildProcess(failure, output: log) }
            #expect(try String(contentsOf: log, encoding: .utf8) == "failure\n")
        }
    }

    @Test func bootTimeoutResetsBeforeTryingAnotherDestination() throws {
        let run = try reserve()
        var resets = 0
        let summary = try store.runVerification(
            run,
            boot: { true },
            execute: { nil },
            inventory: unexpectedInventory,
            reset: { _, _ in resets += 1 }
        )
        #expect(summary == nil)
        #expect(resets == 1)
        #expect(try store.read().simulatorCount == 0)
    }

    @Test func testFailureIsTerminalEvenIfResetSucceeds() throws {
        let run = try reserve()
        var resets = 0
        #expect(throws: RunProblem.self) {
            try store.runVerification(
                run,
                boot: { true },
                execute: { throw RunProblem("Test failed") },
                inventory: unexpectedInventory,
                reset: { _, _ in resets += 1 }
            )
        }
        #expect(resets == 1)
        let record = try #require(try store.read().runs.first)
        #expect(record.phase == .failed)
        #expect(record.buildError == "Test failed")
    }

    @Test func failedResetIsolatesTheDeviceAndCannotPass() throws {
        let run = try reserve()
        #expect(throws: RunProblem.self) {
            try store.runVerification(
                run,
                boot: { true },
                execute: { .tests(1) },
                inventory: unexpectedInventory,
                reset: { _, _ in throw RunProblem("Reset failed") }
            )
        }
        #expect(try store.read().runs.first?.phase == .isolated)
    }

    @Test func fixtureUsesOneLaunchOnTheReservedSimulatorAndReportsAPNG() throws {
        let run = try reserve()
        let device = try #require(run.device)
        let product = try fixtureProduct()
        var commands: [[String]] = []
        var resets = 0
        let summary = try store.runVerification(
            run,
            boot: { true },
            execute: {
                let pid = try RunXcode.launchFixture(product, device: device, port: 49155) { arguments in
                    commands.append(arguments)
                    return arguments.first == "launch" ? "example.fixture: 1234" : ""
                }
                #expect(pid == 1234)
                return .rendered
            },
            inventory: unexpectedInventory,
            reset: { devices, id in
                #expect(id == run.id)
                #expect(devices.map(\.id) == [device])
                resets += 1
            }
        )
        #expect(
            commands == [
                ["install", device.uuidString, product.url.path(percentEncoded: false)],
                ["launch", device.uuidString, "example.fixture", "--simless-port", "49155"],
            ]
        )
        #expect(summary == "Run \(run.id) rendered a PNG on \(profile.label).")
        #expect(resets == 1)
        #expect(try store.read().runs.first?.phase == .finished)
    }

    @Test func fixtureRejectsWrongBundleMissingOrAmbiguousProcessIDs() throws {
        let product = try fixtureProduct()
        for message in [
            "", "other.app: 1234", "example.fixture: -1", "example.fixture: 0", "example.fixture: 1",
            "example.fixture: 2147483648", "example.fixture: +123", "example.fixture: 00123",
            "example.fixture: 123\nexample.fixture: 124", "example.fixture: 123 extra",
        ] {
            #expect(throws: RunProblem.self) {
                try RunXcode.launchFixture(product, device: UUID(), port: 49155) { _ in message }
            }
        }
    }

    @Test func fixtureInstallFailureNeverLaunchesOrFallsBackAfterStarting() throws {
        let run = try reserve()
        let product = try fixtureProduct()
        let device = try #require(run.device)
        var calls = 0
        var resets = 0
        #expect(throws: RunProblem.self) {
            try store.runVerification(
                run,
                boot: { true },
                execute: {
                    _ = try RunXcode.launchFixture(product, device: device, port: 49155) { arguments in
                        #expect(arguments.first == "install")
                        calls += 1
                        throw RunProblem("Install failed.")
                    }
                    return .rendered
                },
                inventory: unexpectedInventory,
                reset: { _, _ in resets += 1 }
            )
        }
        #expect(calls == 1)
        #expect(resets == 1)
        #expect(try store.read().runs.first?.phase == .failed)
    }

    @Test func lossOfTheFixtureServerAfterLaunchIsTerminal() throws {
        let run = try reserve()
        var resets = 0
        #expect(throws: RunProblem.self) {
            try store.runVerification(
                run,
                boot: { true },
                execute: { throw VerificationSimulatorUnavailable(reason: "The fixture server stopped.") },
                inventory: unexpectedInventory,
                reset: { _, _ in resets += 1 }
            )
        }
        #expect(resets == 1)
        #expect(try store.read().runs.first?.buildError == "The fixture server stopped.")
    }

    @Test func testArgumentsPinOneDeviceAndKeepSelectorsIntact() {
        let device = UUID()
        let args = RunXcode.testArguments(
            device: device,
            tests: ["Demo Tests/Suite", "Demo Tests/Other/method"],
            result: temporary.url
        )
        #expect(
            args == [
                "-destination", "platform=iOS Simulator,id=\(device)", "-parallel-testing-enabled", "NO",
                "-resultBundlePath", temporary.url.path(percentEncoded: false), "-only-testing:Demo Tests/Suite",
                "-only-testing:Demo Tests/Other/method", "test", "CODE_SIGNING_ALLOWED=NO",
            ]
        )
    }

    @Test func resultsRequireAPassingMatchForEverySelectorOnTheReservedDevice() throws {
        let device = UUID()
        let json = """
            {"devices":[{"deviceId":"\(device)"}],"testNodes":[
              {"nodeType":"Unit test bundle","name":"DemoTests","children":[
                {"nodeType":"Test Suite","name":"Display name","children":[
                  {"nodeType":"Test Case","name":"Example","nodeIdentifier":"Suite/works()","result":"Passed"},
                  {"nodeType":"Test Case","name":"Missing","nodeIdentifier":"Suite/other()","result":"Skipped"}
                ]}
              ]}
            ]}
            """
        let report = try JSONDecoder().decode(SimulatorTestReport.self, from: Data(json.utf8))
        let selectors = ["DemoTests", "DemoTests/Suite", "DemoTests/Suite/works", "DemoTests/Suite/works()"]
        #expect(try report.passed(selectors, on: device) == 1)
        #expect(throws: RunProblem.self) { try report.passed(selectors, on: UUID()) }
        for missing in ["OtherTests", "DemoTests/Suite/other", "DemoTests/Sui", "DemoTests/Suite/work"] {
            #expect(throws: RunProblem.self) { try report.passed(selectors + [missing], on: device) }
        }
        let empty = SimulatorTestReport(devices: report.devices, testNodes: [])
        #expect(throws: RunProblem.self) { try empty.passed(selectors, on: device) }
    }
}
#endif
