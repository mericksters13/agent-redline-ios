#if os(macOS)
import Foundation

struct VerificationSimulatorUnavailable: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

extension RunLedger {
    /// Do not leave a queued job when the caller tries another destination.
    mutating func claimVerification(
        family: String,
        inventory: RunXcode.Inventory,
        cpu: Int?,
        memory: Bool,
        excluding rejected: Set<UUID> = [],
        busy: (String) -> Void = { _ in },
        request: (SimulatorProfile) -> RunRequest
    ) throws -> (SimulatorRun, ManagedSimulator)? {
        let installed = Set(inventory.profiles)
        let compatible = devices.filter { device in
            !rejected.contains(device.id) && device.profile.type.lowercased().hasPrefix(family + "-")
                && device.profile.runtime.hasPrefix("iOS-") && installed.contains(device.profile)
                && (try? inventory.verified(device)) != nil
        }
        guard !compatible.isEmpty else {
            throw VerificationSimulatorUnavailable(reason: "no compatible managed \(family) simulator")
        }
        if let pressure = limits.pauseReason(cpu: cpu, memory: memory) {
            busy(pressure)
            return nil
        }
        var reason: String?
        // Prefer newer runtimes when a project has raised its minimum deployment target.
        for device in compatible.sorted(by: {
            $0.profile.runtime.compare($1.profile.runtime, options: .numeric) == .orderedDescending
        }) {
            guard occupant(device.id) == nil, inventory.canVerify(device) else { continue }
            var candidate = self
            let run = try candidate.claim(request(device.profile), pressure: nil, preferredDevice: device.id)
            guard run.phase == .building, try candidate.reservation(run.id, phase: .building) == [device] else {
                reason = run.reason
                continue
            }
            self = candidate
            return (run, device)
        }
        busy(reason ?? "No matching managed simulator is idle and ready.")
        return nil
    }
}

extension RunXcode.Inventory {
    fileprivate func canVerify(_ device: ManagedSimulator) -> Bool {
        guard (try? ready(device)) == true else { return false }
        return (try? checkPairs([device], expected: nil)) != nil
    }
}

extension RunStore {
    func verifyOnSimulator(
        project: URL,
        scheme: String,
        tests: [String],
        family: String,
        session: String,
        render: VerificationRender? = nil,
        started: () -> Void = {},
        busy: (String) -> Void = { _ in }
    ) throws -> String? {
        guard tests.isEmpty == (render != nil) else {
            throw RunProblem("Select either tests or one fixture to render.")
        }
        try? relieveDisk()
        let xcode = RunXcode(store: self)
        guard let inventory = try? xcode.inventory() else {
            throw VerificationSimulatorUnavailable(reason: "Xcode could not list simulators")
        }
        return try verifyCandidates(
            claim: { rejected in
                let cpu = Self.cpuLoad()
                let memory = memoryWarning
                var reason: String?
                let claim = try change { ledger in
                    try ledger.claimVerification(
                        family: family,
                        inventory: inventory,
                        cpu: cpu,
                        memory: memory,
                        excluding: rejected,
                        busy: { reason = $0 },
                        request: { profile in
                            RunRequest(
                                key: UUID().uuidString,
                                session: session,
                                agent: "Redline",
                                task: render == nil ? "Test \(scheme)" : "Render \(scheme)",
                                project: project.path(percentEncoded: false),
                                scheme: scheme,
                                profile: profile
                            )
                        }
                    )
                }
                if let reason { busy(reason) }
                return claim
            },
            check: { run, device in
                started()
                var product: RunXcode.Product?
                let summary = try runVerification(
                    run,
                    boot: {
                        try RunXcode.requireTestDestination(device) { log in
                            let file = try xcode.xcodebuild(run, ["-showdestinations"], log: log)
                            return try String(contentsOf: file, encoding: .utf8)
                        }
                        if render != nil {
                            product = try xcode.buildProducts(run, devices: [device]).first
                            guard product != nil else { throw RunProblem("The scheme did not build a simulator app.") }
                        }
                        guard try read().reservation(run.id, phase: .building) == [device],
                            let fresh = try? xcode.inventory(), fresh.canVerify(device)
                        else { return false }
                        return (try? xcode.simctl(["boot", device.id.uuidString])) != nil
                    },
                    execute: {
                        guard (try? xcode.simctl(["bootstatus", device.id.uuidString])) != nil,
                            let state = try? xcode.inventory(), (try? state.verified(device).state) == "Booted"
                        else { return nil }
                        try state.checkPairs([device], expected: nil)
                        guard try read().reservation(run.id, phase: .building) == [device] else {
                            throw RunProblem("The simulator reservation changed.")
                        }
                        if let render {
                            guard let product else { throw RunProblem("The simulator app is missing.") }
                            let port = try VerificationRender.availablePort()
                            let pid = try RunXcode.launchFixture(product, device: device.id, port: port) { arguments in
                                let live = try xcode.inventory()
                                try live.checkPairs([device], expected: nil)
                                guard try live.verified(device).state == "Booted",
                                    try read().reservation(run.id, phase: .building) == [device]
                                else { throw RunProblem("The simulator reservation changed.") }
                                return try xcode.simctl(arguments)
                            }
                            try render.capture(port: port, pid: pid)
                            return .rendered
                        }
                        return .tests(try xcode.verifyTests(run, device: device.id, tests: tests))
                    },
                    inventory: xcode.inventory,
                    reset: xcode.reset
                )
                if summary == nil { busy("The reserved simulator did not finish starting.") }
                return summary
            }
        )
    }

    /// A scheme may support only some of the available devices.
    ///
    /// A failed destination probe or a boot timeout releases its reservation before the next attempt.
    func verifyCandidates(
        claim: (Set<UUID>) throws -> (SimulatorRun, ManagedSimulator)?,
        check: (SimulatorRun, ManagedSimulator) throws -> String?
    ) throws -> String? {
        var attempted = Set<UUID>()
        var retryable = false
        do {
            while let (run, device) = try claim(attempted) {
                do {
                    if let summary = try check(run, device) { return summary }
                    retryable = true
                } catch is VerificationSimulatorUnavailable {
                    // The scheme does not support this device. Try the next one.
                }
                guard attempted.insert(device.id).inserted else { return nil }
            }
        } catch is VerificationSimulatorUnavailable where retryable {
            // At least one device could still work on the next pass.
            return nil
        }
        return nil
    }

    enum VerificationResult {
        case tests(Int)
        case rendered
    }

    /// Keep a failed test or unsafe reset distinct from an unavailable simulator.
    func runVerification(
        _ run: SimulatorRun,
        boot: () throws -> Bool,
        execute: () throws -> VerificationResult?,
        inventory: () throws -> RunXcode.Inventory,
        reset: ([ManagedSimulator], UUID) throws -> Void
    ) throws -> String? {
        var booted = false
        var result: VerificationResult?
        var failure: Error?
        do {
            try prepare(run.id)
            booted = try boot()
            if booted { result = try execute() }
            if case .tests(let count) = result, count < 1 { throw RunProblem("No tests ran.") }
        } catch {
            failure = error
        }
        let detail = failure?.localizedDescription
        let completed = try release(
            run.id,
            phase: .building,
            failed: detail ?? (result == nil ? "The simulator was unavailable." : nil)
        ) { devices, id in
            if booted {
                try reset(devices, id)
            } else {
                // A failed boot command can still start a simulator. An external tool can also
                // take it during the build. Only release an unchanged, idle device.
                let state = try inventory()
                guard devices.allSatisfy(state.canVerify) else {
                    throw RunProblem("This simulator may be in use outside Redline.")
                }
            }
        }
        if completed.phase == .isolated {
            let reason = completed.reason ?? "The simulator could not be reset."
            throw RunProblem("Run \(run.id): \(detail.map { $0 + " " } ?? "")\(reason)")
        }
        if !booted, let unavailable = failure as? VerificationSimulatorUnavailable { throw unavailable }
        if let detail { throw RunProblem("Run \(run.id): \(detail)") }
        switch result {
        case .rendered:
            return "Run \(run.id) rendered a PNG on \(run.request.profile.label)."
        case .tests(let count):
            return "Run \(run.id) passed \(count) \(count == 1 ? "test" : "tests") on \(run.request.profile.label)."
        case nil:
            return nil
        }
    }
}

extension RunXcode {
    static func launchFixture(
        _ product: Product,
        device: UUID,
        port: UInt16,
        command: ([String]) throws -> String
    ) throws -> Int32 {
        _ = try command(["install", device.uuidString, product.url.path(percentEncoded: false)])
        let response = try command(["launch", device.uuidString, product.bundle, "--simless-port", String(port)])
        // simctl prints exactly the bundle identifier and the new process ID.
        guard let pid = Int32(response.dropFirst(product.bundle.count + 2)),
            pid > 1, response == "\(product.bundle): \(pid)"
        else { throw RunProblem("Xcode did not confirm the app's process ID.") }
        return pid
    }

    /// Allow fallback only after Xcode successfully lists the scheme's destinations.
    static func requireTestDestination(_ device: ManagedSimulator, list: (String) throws -> String) throws {
        var receivedList = false
        do {
            try checkDestinations([device], platform: "iOS Simulator") { log in
                receivedList = false
                let response = try list(log)
                receivedList = true
                return response
            }
        } catch  where receivedList {
            throw VerificationSimulatorUnavailable(reason: error.localizedDescription)
        }
    }

    static func testArguments(device: UUID, tests: [String], result: URL) -> [String] {
        [
            "-destination", "platform=iOS Simulator,id=\(device.uuidString)",
            "-parallel-testing-enabled", "NO", "-resultBundlePath", result.path(percentEncoded: false),
        ] + tests.map { "-only-testing:\($0)" } + ["test", "CODE_SIGNING_ALLOWED=NO"]
    }

    fileprivate func verifyTests(_ run: SimulatorRun, device: UUID, tests: [String]) throws -> Int {
        let result = store.folder(run.id).appending(component: "Verification.xcresult")
        _ = try xcodebuild(run, Self.testArguments(device: device, tests: tests, result: result), log: "test.log")
        guard
            let json = CommandOutput.run(
                URL(filePath: "/usr/bin/xcrun"),
                [
                    "xcresulttool", "get", "test-results", "tests", "--compact", "--path",
                    result.path(percentEncoded: false),
                ],
                timeout: 120,
                maximumBytes: 32 * 1024 * 1024
            ), let report = try? JSONDecoder().decode(SimulatorTestReport.self, from: Data(json.utf8))
        else { throw RunProblem("Could not verify the test results. See test.log in the run folder.") }
        return try report.passed(tests, on: device)
    }
}

/// Xcode can exit successfully even when a test selector matched nothing.
struct SimulatorTestReport: Decodable {
    struct Device: Decodable { let deviceId: UUID }
    struct Node: Decodable {
        let nodeType: String
        let name: String
        let result: String?
        let nodeIdentifier: String?
        let children: [Node]?
    }
    let devices: [Device]
    let testNodes: [Node]

    func passed(_ tests: [String], on device: UUID) throws -> Int {
        guard !devices.isEmpty, devices.allSatisfy({ $0.deviceId == device }) else {
            throw RunProblem("The test results do not match the reserved simulator.")
        }
        var passed = Set<String>()
        func visit(_ node: Node, bundle: String?) throws {
            guard node.result != "Failed" else { throw RunProblem("A test failed. See test.log in the run folder.") }
            let target = ["Unit test bundle", "UI test bundle"].contains(node.nodeType) ? node.name : bundle
            if node.nodeType == "Test Case", node.result == "Passed", let target, let id = node.nodeIdentifier {
                let name = id.hasSuffix("()") ? String(id.dropLast(2)) : id
                passed.insert("\(target)/\(name)")
            }
            for child in node.children ?? [] { try visit(child, bundle: target) }
        }
        for node in testNodes { try visit(node, bundle: nil) }
        guard !passed.isEmpty else { throw RunProblem("No passing test results were recorded.") }
        for selector in tests {
            let name = selector.hasSuffix("()") ? String(selector.dropLast(2)) : selector
            guard passed.contains(where: { $0 == name || $0.hasPrefix(name + "/") })
            else { throw RunProblem("No passing test matched \(selector).") }
        }
        return passed.count
    }
}
#endif
