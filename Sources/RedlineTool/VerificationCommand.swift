#if os(macOS)
import Foundation

/// Only an explicitly selected test can move between runners without changing the check.
struct VerificationRequest {
    enum Destination: String {
        case simless = "simless"
        case simulator = "simulator"
    }

    struct Configuration: Decodable {
        struct Tests: Decodable {
            var simulatorOnly: [String: String]?
            var skip: [String]?
            var uiSources: [String: String]?
            var uiDevices: [String: [String]]?
        }
        var project: String
        var scheme: String
        var testTarget: String
        var device: String?
        var idiom: String?
        var settle: Double?
        var tests: Tests?
        var buildConcurrency: Int?
    }

    let directory: URL
    let root: URL
    let project: URL?
    let scheme: String?
    let family: String
    let tests: [String]
    let render: VerificationRender?
    let native: [String]
    let compilerCount: Int?
    let order: [Destination]
    let reason: String?
    let wait: Int

    static func configRoot(_ directory: URL) -> URL? {
        var next = directory.standardizedFileURL.resolvingSymlinksInPath()
        while next.path != "/" {
            if FileManager.default.fileExists(atPath: next.appending(component: ".simless.json").path) {
                return next
            }
            next.deleteLastPathComponent()
        }
        return nil
    }

    private static func validTest(_ id: String) -> Bool {
        let components = id.split(separator: "/", omittingEmptySubsequences: false)
        return (1...3).contains(components.count)
            && components.allSatisfy { part in
                !part.isEmpty && part.first != "-" && part.first != "."
                    && part.allSatisfy { $0.isLetter || $0.isNumber || "_.-()".contains($0) }
            }
    }

    // Target and suite requests include their children. A method may have trailing parentheses.
    static func overlaps(_ a: String, _ b: String) -> Bool {
        let x = a.hasSuffix("()") ? String(a.dropLast(2)) : a
        let y = b.hasSuffix("()") ? String(b.dropLast(2)) : b
        return x == y || x.hasPrefix(y + "/") || y.hasPrefix(x + "/")
    }

    init(_ args: [String], directory: URL) throws {
        let passThrough = args.first == "simless"
        var check = passThrough ? Array(args.dropFirst()) : args
        let cwd = directory.standardizedFileURL.resolvingSymlinksInPath()
        let configRoot = Self.configRoot(cwd)
        let folder = configRoot ?? URL(filePath: Worktree.root(of: cwd.path), directoryHint: .isDirectory)
        let config = configRoot.flatMap {
            try? JSONDecoder().decode(
                Configuration.self,
                from: Data(contentsOf: $0.appending(component: ".simless.json"))
            )
        }
        // Bare Simless test means the configured default unit target.
        if passThrough, check == ["test"], let target = config?.testTarget, Self.validTest(target) {
            check.append(target)
        }
        guard let verb = check.first else { throw RunProblem(VerificationCommand.help) }
        var flags: [String: String] = [:]
        let screenshot: VerificationRender?
        if verb == "render", let config,
            let selection = Self.screenshot(check, at: cwd, config: config, native: passThrough)
        {
            screenshot = selection.0
            check = selection.1
            flags = selection.2
        } else {
            screenshot = nil
        }
        let nativeOnly =
            passThrough && screenshot == nil
            && (verb != "test" || check.count == 1 || check[1] == "all" || check[1] == "ui"
                || check.dropFirst().contains(where: { $0.hasPrefix("-") }))
        guard
            screenshot != nil || verb == "test"
                || (passThrough && ["up", "render", "act", "reload", "down"].contains(verb)),
            !(verb == "down" && check.contains("--all"))
        else { throw RunProblem(VerificationCommand.help) }

        var selected: [String] = []
        if !nativeOnly && screenshot == nil {
            var rest = check.dropFirst()
            while let item = rest.popFirst() {
                if !passThrough && ["--project", "--scheme", "--prefer", "--require", "--wait"].contains(item) {
                    guard flags[item] == nil, let value = rest.popFirst(), !value.isEmpty, !value.hasPrefix("-")
                    else { throw RunProblem(VerificationCommand.help) }
                    flags[item] = value
                } else {
                    guard Self.validTest(item), item != "all", item != "ui" else {
                        throw RunProblem(VerificationCommand.help)
                    }
                    selected.append(item)
                }
            }
            guard !selected.isEmpty else { throw RunProblem(VerificationCommand.help) }
        }
        guard flags["--prefer"] == nil || flags["--require"] == nil,
            let first = Destination(rawValue: flags["--prefer"] ?? flags["--require"] ?? "simless"),
            let timeout = Int(flags["--wait"] ?? "30"), (0...3600).contains(timeout)
        else { throw RunProblem(VerificationCommand.help) }

        func projectPath(_ path: String, in base: URL) -> URL {
            // Resolving symlinks can drop the trailing slash on a directory.
            let directory = URL(filePath: base.path, directoryHint: .isDirectory)
            return URL(filePath: path, relativeTo: directory).absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
        }
        let configured = config.flatMap { configuration -> URL? in
            let path = projectPath(configuration.project, in: folder)
            guard path.path.hasPrefix(folder.path + "/") else { return nil }
            return path
        }
        if config != nil && configured == nil && flags["--project"] == nil {
            throw RunProblem("The configured project must be inside the Simless checkout.")
        }
        var file = flags["--project"].map { projectPath($0, in: cwd) } ?? configured
        if file == nil && !nativeOnly {
            // Never choose between two projects or silently change the scheme.
            for location in [cwd, folder] {
                let choices =
                    (try? FileManager.default.contentsOfDirectory(at: location, includingPropertiesForKeys: nil))?
                    .filter { ["xcodeproj", "xcworkspace"].contains($0.pathExtension) } ?? []
                if !choices.isEmpty {
                    if choices.count == 1 { file = choices[0] }
                    break
                }
            }
        }
        if let file {
            guard ["xcodeproj", "xcworkspace"].contains(file.pathExtension),
                (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { throw RunProblem("Choose an existing .xcodeproj or .xcworkspace.") }
        }
        let plan =
            flags["--scheme"] ?? (file?.path == configured?.path ? config?.scheme : nil)
            ?? file?.deletingPathExtension().lastPathComponent
        self.directory = cwd
        self.root = folder
        self.project = file
        self.scheme = plan
        self.family = (screenshot?.device ?? config?.device?.lowercased()) == "ipad" ? "ipad" : "iphone"
        self.render = screenshot
        self.tests = selected
        self.native = nativeOnly || screenshot != nil ? check : ["test"] + selected
        self.compilerCount = config?.buildConcurrency
        self.wait = timeout

        if nativeOnly {
            order = [.simless]
            reason = "This command requires the Simless interface."
            return
        }
        guard file != nil, let plan, !plan.isEmpty, !plan.hasPrefix("-") else {
            throw RunProblem("Specify --project and --scheme for this test.")
        }
        let required = Set(config?.tests?.simulatorOnly?.keys.map { $0 } ?? [])
        let excluded = config?.tests?.skip ?? []
        let ui = config?.tests?.uiDevices?.values.flatMap { $0 } ?? []
        let portable =
            config != nil && configured?.path == file?.path && config?.scheme == plan
            && selected.allSatisfy { test in
                let target = String(test.prefix(while: { $0 != "/" }))
                return target == config?.testTarget && !target.lowercased().contains("uitest")
                    && config?.tests?.uiSources?[target] == nil
                    && !ui.contains { Self.overlaps(test, $0) }
                    && !required.contains { Self.overlaps(test, $0) }
                    && !excluded.contains { Self.overlaps(test, $0) }
            }
        if !portable {
            guard flags["--require"] != "simless" else {
                throw RunProblem("This test needs a matching Simless project and a portable unit test selection.")
            }
            order = [.simulator]
            reason = config == nil ? "No matching Simless configuration." : "The selection requires a simulator."
        } else if flags["--require"] != nil {
            order = [first]
            reason = "Required destination."
        } else {
            order = [first, first == .simless ? .simulator : .simless]
            reason = nil
        }
    }
}

enum VerificationCommand {
    static let help = """
        redline verify test Target[/Suite[/test]] ... [--project App.xcodeproj] [--scheme App]
            [--prefer simless|simulator | --require simless|simulator] [--wait seconds]
        redline verify render Fixture --png file.png [--dark] [--idiom phone|pad] [--settle milliseconds]
            [--device iphone|iphone-small|iphone-max|ipad] [--prefer simless|simulator | --require simless|simulator] [--wait seconds]
        redline verify simless <up|test|render|act|reload|down> [arguments]
        Selected unit tests use an available compatible runner. UI and simulator-only checks stay on
        managed simulators. Native Simless operations keep their arguments. Default wait is 30 seconds.
        """

    enum Attempt {
        case unavailable(String)
        case busy
        case waiting(String)
        case completed(Int32)
    }

    /// Only missing capacity or unsupported checks can switch runners.
    static func route(
        _ request: VerificationRequest,
        report: (String) -> Void,
        attempt: (VerificationRequest.Destination) throws -> Attempt
    ) throws -> Int32 {
        try route(request, store: nil, report: report) { destination, _ in try attempt(destination) }
    }

    /// The runner calls started only after it owns a slot or simulator.
    static func route(
        _ request: VerificationRequest,
        store: RunStore?,
        report: (String) -> Void,
        attempt: (VerificationRequest.Destination, () -> Void) throws -> Attempt
    ) throws -> Int32 {
        let id = UUID()
        func record(_ status: String, _ destination: VerificationRequest.Destination?, _ reason: String) {
            guard let store else { return }
            let row = VerificationActivity(
                id: id,
                title: request.activityTitle,
                destination: destination?.displayName,
                reason: reason,
                status: status,
                date: .now,
                worker: status == "Running" || status == "Waiting" ? getpid() : nil
            )
            // A dashboard write must not change the result of the check.
            try? store.change { $0.recordVerification(row) }
        }
        let deadline = ContinuousClock.now + .seconds(request.wait)
        if let reason = request.reason { report(reason) }
        var previous = ""
        var unavailable: [VerificationRequest.Destination: String] = [:]
        repeat {
            var blocked: [String] = []
            var explanations: [String] = []
            var retry = false
            var hasWaitDetail = false
            var acquired = false
            for destination in request.order {
                let name = destination.rawValue
                let decision =
                    explanations.first ?? request.reason
                    ?? (previous.isEmpty ? "Preferred destination." : "A slot became available.")
                let result: Attempt
                do {
                    result =
                        try unavailable[destination].map(Attempt.unavailable)
                        ?? attempt(destination) {
                            acquired = true
                            record("Running", destination, decision)
                        }
                } catch {
                    record("Failed", destination, decision)
                    throw error
                }
                switch result {
                case .completed(let status):
                    record(status == 0 ? "Passed" : "Failed", destination, decision)
                    return status
                case .unavailable(let reason):
                    // A Simless test can report that it requires a simulator only at runtime.
                    // Do not start that test on Simless again while waiting for the pool.
                    unavailable[destination] = reason
                    blocked.append("\(name) unavailable (\(reason))")
                    explanations.append(destination.unavailableMessage)
                case .waiting(let reason):
                    retry = true
                    let detail = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
                    blocked.append("\(name) busy (\(detail))")
                    let message = destination.waitingMessage(reason)
                    if message != destination.busyMessage { hasWaitDetail = true }
                    explanations.append(message)
                case .busy:
                    retry = true
                    blocked.append("\(name) busy")
                    explanations.append(destination.busyMessage)
                }
                if let next = request.order.last, destination != next, !previous.hasPrefix(blocked[0]) {
                    report("\(blocked[0]). Trying \(next.rawValue).")
                }
            }
            let reasons = blocked.joined(separator: ", ")
            let waiting =
                explanations.count == 2 && unavailable.isEmpty && !hasWaitDetail
                ? "Both destinations are busy." : explanations.joined(separator: " ")
            guard retry else {
                record("Unavailable", nil, waiting)
                throw RunProblem("No compatible destination. \(reasons).")
            }
            guard ContinuousClock.now < deadline else {
                record("Timed out", nil, waiting)
                report("No check started. \(reasons). Retry when a destination is free.")
                return 75
            }
            if acquired || previous != reasons { record("Waiting", nil, waiting) }
            if previous != reasons { report("Waiting for a compatible destination. \(reasons).") }
            previous = reasons
            Thread.sleep(forTimeInterval: min(1, TimeInterval(request.wait)))
        } while true
    }
}
#endif
