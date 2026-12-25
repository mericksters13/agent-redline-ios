#if os(macOS)
import Foundation

extension VerificationCommand {
    static func executable(environment: [String: String]) -> URL? {
        let home = AgentSettings.homeDirectory(in: environment).path
        let managed = URL(fileURLWithPath: home).appending(path: ".local/bin/simless")
        let pool = URL(fileURLWithPath: home).appending(path: "Library/Application Support/Redline/runs/simless-v1")
        if FileManager.default.fileExists(atPath: pool.appending(component: "legacy.json").path) {
            return FileManager.default.isExecutableFile(atPath: managed.path) ? managed : nil
        }
        let search = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        for directory in search + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] {
            let file = URL(filePath: directory, directoryHint: .isDirectory).appending(component: "simless")
            if FileManager.default.isExecutableFile(atPath: file.path),
                (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false
            {
                return file
            }
        }
        return nil
    }

    /// Finish reading a piped selection before taking a slot.
    ///
    /// Rewind the private file for each retry, even if the previous process read every byte.
    static func testList(from input: FileHandle, idleMilliseconds: Int32 = 30_000) throws -> FileHandle {
        let path = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString).path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RunProblem("Cannot save the test list.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard unlink(path) == 0 else { throw RunProblem("Cannot remove the temporary test list.") }
        var source = pollfd(fd: input.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let ready = poll(&source, 1, idleMilliseconds)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw RunProblem("No test list arrived. Finish the input or use a file.") }
            let count = read(source.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw RunProblem("Cannot read the test list.") }
            if count == 0 { return file }
            try file.write(contentsOf: buffer.prefix(count))
        }
    }

    static func execute(
        _ request: VerificationRequest,
        store: RunStore,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        input: FileHandle = .standardInput,
        writeJSON: (Data) -> Void = { FileHandle.standardOutput.write($0) },
        report: (String) -> Void = printError
    ) throws -> Int32 {
        let session = "verify-\(UUID().uuidString)"
        let json = ["up", "reload"].contains(request.native.first) && request.native.contains("--json")
        let piped =
            request.native.first == "test"
            && zip(request.native, request.native.dropFirst()).contains { $0 == "--from" && $1 == "-" }
        let selection = piped ? try testList(from: input) : nil
        defer { try? selection?.close() }
        var output = Data()
        var timedOut = false
        defer {
            // A pipeline must receive exactly one response, even after several busy attempts.
            if json {
                if output.isEmpty {
                    let error = timedOut ? "Simless is busy." : "Redline could not start Simless."
                    output = Data("{\"ok\":false,\"error\":\"\(error)\",\"diagnostics\":[]}\n".utf8)
                }
                writeJSON(output)
            }
        }
        let status = try route(request, store: store, report: report) { destination, started in
            switch destination {
            case .simulator:
                guard let file = request.project, let scheme = request.scheme,
                    !request.tests.isEmpty || request.render != nil
                else {
                    return .unavailable("no matching Xcode test")
                }
                do {
                    var reason: String?
                    guard
                        let summary = try store.verifyOnSimulator(
                            project: file,
                            scheme: scheme,
                            tests: request.tests,
                            family: request.family,
                            session: session,
                            render: request.render,
                            started: started,
                            busy: { reason = $0 }
                        )
                    else { return reason.map(Attempt.waiting) ?? .busy }
                    report("Redline used a managed simulator. \(summary)")
                    return .completed(0)
                } catch let unavailable as VerificationSimulatorUnavailable {
                    return .unavailable(unavailable.reason)
                }
            case .simless:
                guard let tool = executable(environment: environment) else {
                    return .unavailable("Simless is not installed")
                }
                guard VerificationRequest.configRoot(request.directory) != nil else {
                    return .unavailable("this checkout has no Simless configuration")
                }
                let needsHost = request.render != nil && !hasRenderHost(for: request.root)
                let building = needsHost || ["up", "test", "reload"].contains(request.native.first)
                guard
                    let lease = try store.claimSimless(
                        root: request.root,
                        building: building,
                        compilerCount: request.compilerCount
                    )
                else { return .busy }
                defer { lease.release() }
                started()

                let results = SimlessTestReport.file(for: request.root)
                let previous = try? FileStamp(request.render?.output ?? results)
                // A job must not raise the disk target or extend the life of idle hosts.
                var child = environment
                // Avoid routing the same request twice. Simless still enforces both limits.
                child["REDLINE_SIMLESS_CHILD"] = "1"
                for key in [
                    "SIMLESS_DISK_LIMIT_GB", "SIMLESS_HOST_IDLE_MINUTES", "SIMLESS_STANDBY_IDLE_MINUTES",
                    "SIMLESS_GONE_MINUTES", "SIMLESS_UNUSED_DAYS",
                ] {
                    child.removeValue(forKey: key)
                }
                func run(_ arguments: [String]) throws -> Int32? {
                    let process = Process()
                    if let selection {
                        try selection.seek(toOffset: 0)
                        process.standardInput = selection
                    }
                    process.executableURL = tool
                    process.arguments = arguments
                    process.currentDirectoryURL = request.directory
                    process.environment = child
                    let pipe = json ? Pipe() : nil
                    if let pipe { process.standardOutput = pipe }
                    do { try process.run() } catch { return nil }
                    if let pipe { output = pipe.fileHandleForReading.readDataToEndOfFile() }
                    process.waitUntilExit()
                    return process.terminationReason == .exit ? process.terminationStatus : 1
                }
                report("Redline selected Simless.")
                if needsHost {
                    guard let setup = try run(["up", "--no-tests"]) else {
                        return .unavailable("could not start Simless")
                    }
                    if setup == 75 { return .busy }
                    guard setup == 0 else { return .completed(setup) }
                }
                guard let status = try run(request.native) else { return .unavailable("could not start Simless") }
                if status == 75 { return .busy }
                // Preserve stdout (including JSON) and exit status. Never retry a failed check.
                guard status == 0 else { return .completed(status) }
                if let render = request.render {
                    guard let stamp = try? FileStamp(render.output), !stamp.isDirectory, stamp != previous else {
                        throw RunProblem("Simless returned no fresh image.")
                    }
                    try VerificationRender.validatePNG(Data(contentsOf: render.output))
                }
                guard !request.tests.isEmpty else { return .completed(status) }
                let summary = try SimlessTestReport.read(results, previous: previous)
                return try summary.outcome(for: request.tests)
            }
        }
        timedOut = status == 75
        return status
    }
}

/// Simless can return success for tests explicitly skipped as simulator-only.
struct SimlessTestReport: Decodable {
    struct Test: Decodable { let status: String }
    let ok: Bool
    let tests: [String: Test]

    static func file(for root: URL) -> URL {
        let folder = "\(SimlessLease.worktreeKey(root))-\(root.lastPathComponent)"
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/simless/work/\(folder)/test-results.json")
    }

    static func read(_ file: URL, previous: FileStamp?) throws -> Self {
        guard let stamp = try? FileStamp(file), !stamp.isDirectory, stamp != previous,
            let report = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        else {
            throw RunProblem("Simless returned no fresh test results.")
        }
        return report
    }

    func outcome(for selectors: [String]) throws -> VerificationCommand.Attempt {
        guard ok, !tests.isEmpty,
            tests.values.allSatisfy({
                ["passed", "skipped", "simulator-only"].contains($0.status)
            })
        else { throw RunProblem("Simless reported an incomplete or failed check.") }
        var needsSimulator = false
        for selector in selectors {
            let matches = tests.filter { VerificationRequest.overlaps(selector, $0.key) }
            if matches.values.contains(where: { $0.status == "simulator-only" }) {
                needsSimulator = true
            } else if !matches.values.contains(where: { $0.status == "passed" }) {
                throw RunProblem("No passing Simless result matched \(selector).")
            }
        }
        return needsSimulator ? .unavailable("a selected test requires a simulator") : .completed(0)
    }
}
#endif
