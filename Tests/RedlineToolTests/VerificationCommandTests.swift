#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct VerificationCommandTests {
    private let home = TemporaryFolder("VerificationCommandTests")
    private var store: RunStore { RunStore(HubPaths(root: home.url)) }

    private func fixture(configured: Bool = true) throws -> URL {
        let root = home.url.appending(component: "App")
        try FileManager.default.createDirectory(
            at: root.appending(component: "Demo.xcodeproj"),
            withIntermediateDirectories: true
        )
        if configured {
            let config = """
                {"project":"Demo.xcodeproj","scheme":"Main","testTarget":"DemoTests","device":"ipad",
                 "tests":{"simulatorOnly":{"DemoTests/Layout/size()":"Needs a device window"},"skip":["DemoTests/Legacy"]}}
                """
            try Data(config.utf8).write(to: root.appending(component: ".simless.json"))
        }
        return root
    }

    @Test func differentDestinationsForPortableAndDeviceChecks() throws {
        let root = try fixture()
        let child = root.appending(component: "Sources")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let unit = try VerificationRequest(["simless", "test", "DemoTests/Parser"], directory: child)
        #expect(unit.order == [.simless, .simulator])
        #expect(unit.scheme == "Main")
        #expect(unit.project?.lastPathComponent == "Demo.xcodeproj")
        #expect(unit.family == "ipad")
        #expect(unit.native == ["test", "DemoTests/Parser"])
        for id in [
            "DemoTests", "DemoTests/Layout", "DemoTests/Layout/size", "DemoTests/Legacy/method", "DemoUITests/SignIn",
        ] {
            let selection = try VerificationRequest(["test", id], directory: root)
            #expect(selection.order == [.simulator])
        }
        let defaultSelection = try VerificationRequest(["simless", "test"], directory: root)
        #expect(defaultSelection.order == [.simulator])
        #expect(defaultSelection.tests == ["DemoTests"])
        let mixed = try VerificationRequest(["test", "DemoTests/Parser", "DemoTests/Layout"], directory: root)
        #expect(mixed.order == [.simulator])
        let similar = try VerificationRequest(["test", "DemoTests/LayoutOther"], directory: root)
        #expect(similar.order == [.simless, .simulator])
        let different = try VerificationRequest(["test", "DemoTests/Parser", "--scheme", "Other"], directory: root)
        #expect(different.order == [.simulator])
        #expect(throws: RunProblem.self) {
            _ = try VerificationRequest(["test", "DemoTests/Layout", "--require", "simless"], directory: root)
        }
    }

    @Test func resolvesRelativeProjectsFromTheWorkingDirectory() throws {
        let root = try fixture()
        let request = try VerificationRequest(
            ["test", "DemoTests/Parser", "--project", "App/Demo.xcodeproj", "--scheme", "Main"],
            directory: URL(filePath: home.url.path, directoryHint: .notDirectory)
        )
        #expect(request.project?.path == root.resolvingSymlinksInPath().appending(component: "Demo.xcodeproj").path)
        let other = home.url.appending(component: "Outside.xcodeproj")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let config = #"{"project":"../Outside.xcodeproj","scheme":"Main","testTarget":"DemoTests"}"#
        try Data(config.utf8).write(to: root.appending(component: ".simless.json"))
        #expect(throws: RunProblem.self) {
            _ = try VerificationRequest(["test", "DemoTests/Parser"], directory: root)
        }
    }

    @Test func noConfigurationUsesProjectAndSimulator() throws {
        let root = try fixture(configured: false)
        let request = try VerificationRequest(["test", "DemoTests/Parser"], directory: root)
        #expect(request.order == [.simulator])
        #expect(request.scheme == "Demo")
        try FileManager.default.createDirectory(
            at: root.appending(component: "Second.xcodeproj"),
            withIntermediateDirectories: false
        )
        #expect(throws: RunProblem.self) {
            _ = try VerificationRequest(["test", "DemoTests/Parser"], directory: root)
        }
        let specific = try VerificationRequest(
            ["test", "DemoTests/Parser", "--project", "Demo.xcodeproj", "--scheme", "Demo"],
            directory: root
        )
        #expect(specific.order == [.simulator])
    }

    @Test func fallbackInEitherDirectionBeforeWaiting() throws {
        let root = try fixture()
        for name in ["simulator", "simless"] {
            let request = try VerificationRequest(
                ["test", "DemoTests/Parser", "--prefer", name, "--wait", "0"],
                directory: root
            )
            #expect(request.order.first?.rawValue == name)
            for missing in [true, false] {
                var tried: [VerificationRequest.Destination] = []
                var log: [String] = []
                let result = try VerificationCommand.route(
                    request,
                    report: { log.append($0) },
                    attempt: { candidate in
                        tried.append(candidate)
                        if tried.count == 1 { return missing ? .unavailable("not installed") : .busy }
                        return .completed(0)
                    }
                )
                #expect(result == 0)
                #expect(tried == request.order)
                #expect(log.first?.contains("Trying") == true)
            }
        }
    }

    @Test func noFallbackForRealFailuresOrRequiredDestination() throws {
        let root = try fixture()
        let request = try VerificationRequest(["test", "DemoTests/Parser", "--wait", "0"], directory: root)
        var attempts = 0
        let status = try VerificationCommand.route(
            request,
            report: { _ in },
            attempt: { _ in
                attempts += 1
                return .completed(65)
            }
        )
        #expect(status == 65)
        #expect(attempts == 1)
        #expect(throws: RunProblem.self) {
            try VerificationCommand.route(
                request,
                report: { _ in },
                attempt: { _ in
                    attempts += 1
                    throw RunProblem("Assertion failed.")
                }
            )
        }
        #expect(attempts == 2)
        let required = try VerificationRequest(
            ["test", "DemoTests/Parser", "--require", "simulator", "--wait", "0"],
            directory: root
        )
        #expect(required.order == [.simulator])
        let busy = try VerificationCommand.route(required, report: { _ in }, attempt: { _ in .busy })
        #expect(busy == 75)
    }

    @Test func retriesBothWhenBusyAndPreservesNonportableArguments() throws {
        let root = try fixture()
        let request = try VerificationRequest(["test", "DemoTests/Parser", "--wait", "4"], directory: root)
        var seen: [VerificationRequest.Destination] = []
        let code = try VerificationCommand.route(
            request,
            report: { _ in },
            attempt: { choice in
                seen.append(choice)
                return seen.count == 3 ? .completed(0) : .busy
            }
        )
        #expect(code == 0)
        #expect(seen == [.simless, .simulator, .simless])
        for args in [
            ["render", "Home", "--json", "--png", "a b.png"], ["up", "--no-tests", "--json"], ["test", "ui"],
            ["test", "DemoTests/Parser", "--skip", "DemoTests/Parser/a"],
        ] {
            let native = try VerificationRequest(["simless"] + args, directory: root)
            #expect(native.order == [.simless])
            #expect(native.native == args)
        }
    }

    @Test func compatibleFixtureUsesBothRunnersWithTheSameOptions() throws {
        let root = try fixture()
        let args = [
            "render", "Home.detail", "--device", "iphone", "--idiom", "phone", "--dark", "--settle", "1500",
            "--png", "screen preview.png",
        ]
        let request = try VerificationRequest(args + ["--prefer", "simulator", "--wait", "0"], directory: root)
        let shot = try #require(request.render)
        #expect(request.order == [.simulator, .simless])
        #expect(request.tests.isEmpty)
        #expect(request.native == args)
        #expect(shot.fixture == "Home.detail")
        #expect(shot.device == "iphone")
        #expect(shot.dark && shot.idiom == "phone" && shot.settle == 1500)
        #expect(shot.output.deletingLastPathComponent().path == root.resolvingSymlinksInPath().path)
        let native = try VerificationRequest(["simless"] + args, directory: root)
        #expect(native.order == [.simless, .simulator])
        #expect(native.native == args)
        let tablet = try VerificationRequest(
            ["render", "Home", "--png", "tablet.png", "--require", "simulator"],
            directory: root
        )
        #expect(tablet.order == [.simulator])
        #expect(tablet.family == "ipad")
        #expect(tablet.native.suffix(2) == ["--idiom", "pad"])
        for extra in [["--json"], ["--matrix"], ["--locale", "de"], ["--device", "ipad"], ["--settle", "-3"]] {
            let specific = try VerificationRequest(["simless"] + args + extra, directory: root)
            #expect(specific.order == [.simless])
            #expect(specific.render == nil)
        }
    }

    @Test func renderHostMustBelongToThisCheckout() throws {
        let root = try fixture()
        let folder = "work/\(SimlessLease.worktreeKey(root))-App"
        let cache = home.url.appending(component: "cache")
        let work = cache.appending(path: folder)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let state = cache.appending(component: "state.json")
        let slots = ["slots": [["worktree": root.path]]]
        try JSONEncoder().encode(slots).write(to: state)
        #expect(!VerificationCommand.hasRenderHost(for: root, cache: cache))
        try Data().write(to: work.appending(component: "settings.json"))
        #expect(VerificationCommand.hasRenderHost(for: root, cache: cache))
        let other = ["slots": [["worktree": root.path, "kind": "test"], ["worktree": home.url.path]]]
        try JSONEncoder().encode(other).write(to: state)
        #expect(!VerificationCommand.hasRenderHost(for: root, cache: cache))
    }

    @Test func refusesAmbiguousOrDestructiveArguments() throws {
        let root = try fixture()
        for args in [
            ["test"], ["test", "-only-testing:Test"], ["test", "DemoTests//case"],
            ["test", "DemoTests", "--wait", "-1"],
            ["simless", "clean", "--all"], ["simless", "down", "--all"],
            ["test", "DemoTests", "--prefer", "simless", "--require", "simulator"],
        ] {
            #expect(throws: RunProblem.self) { _ = try VerificationRequest(args, directory: root) }
        }
    }

    @Test func checksFreshSimlessResultsForTheRequestedTests() throws {
        let root = try fixture()
        let file = root.appending(component: "test-results.json")
        let json = #"{"ok":true,"tests":{"DemoTests/Parser/testOne":{"status":"passed"}}}"#
        try Data(json.utf8).write(to: file)
        let report = try SimlessTestReport.read(file, previous: nil)
        let stamp = try FileStamp(file)
        #expect(throws: RunProblem.self) { _ = try SimlessTestReport.read(file, previous: stamp) }
        #expect(throws: RunProblem.self) { _ = try report.outcome(for: ["DemoTests/Parser", "DemoTests/Other"]) }
        guard case .completed(0) = try report.outcome(for: ["DemoTests/Parser"]) else {
            Issue.record("A passing test should count.")
            return
        }
        for status in ["failed", "skipped", "flaky", "not-run", "crashed", "excluded"] {
            let result = SimlessTestReport(ok: true, tests: ["DemoTests/Parser/testOne": .init(status: status)])
            #expect(throws: RunProblem.self) { _ = try result.outcome(for: ["DemoTests/Parser"]) }
        }
    }

    @Test func runtimeSimulatorRequirementDoesNotRestartSimlessWhileWaiting() throws {
        let root = try fixture()
        let job = try VerificationRequest(["test", "DemoTests/Parser", "--wait", "5"], directory: root)
        let result = SimlessTestReport(
            ok: true,
            tests: ["DemoTests/Parser/testOne": .init(status: "simulator-only")]
        )
        var attempts: [VerificationRequest.Destination] = []
        let status = try VerificationCommand.route(
            job,
            report: { _ in },
            attempt: { runner in
                attempts.append(runner)
                if runner == .simless { return try result.outcome(for: job.tests) }
                return attempts.count == 2 ? .waiting("Another build is in progress.") : .completed(0)
            }
        )
        #expect(status == 0)
        #expect(attempts == [.simless, .simulator, .simulator])
    }

    @Test func stalledTestListReleasesWithoutWaitingForEOF() throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForWriting.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data("partial".utf8))
        #expect(throws: RunProblem.self) {
            _ = try VerificationCommand.testList(from: pipe.fileHandleForReading, idleMilliseconds: 25)
        }
    }

    @Test func busyRetryReceivesTheSamePipedTests() throws {
        let root = try fixture()
        let tool = home.url.appending(component: "simless")
        let script = """
            #!/bin/sh
            if [ ! -f first ]; then
              /bin/cat > first
              exit 75
            fi
            /bin/cat > second
            """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let pipe = Pipe()
        let list = Data("DemoTests/First\nDemoTests/Second\n".utf8)
        try pipe.fileHandleForWriting.write(contentsOf: list)
        try pipe.fileHandleForWriting.close()
        let job = try VerificationRequest(["simless", "test", "--from", "-"], directory: root)
        let status = try VerificationCommand.execute(
            job,
            store: store,
            environment: ["HOME": home.url.path, "PATH": home.url.path],
            input: pipe.fileHandleForReading,
            report: { _ in }
        )
        #expect(status == 0)
        for name in ["first", "second"] {
            #expect(try Data(contentsOf: root.appending(component: name)) == list)
        }
        #expect(try store.simlessUsage() == 0)
    }

    @Test func onlyTheFinalJSONResponseReachesTheCaller() throws {
        let root = try fixture()
        let tool = home.url.appending(component: "simless")
        let script = """
            #!/bin/sh
            if [ ! -f retry ]; then
              : > retry
              echo '{"ok":false}'
              exit 75
            fi
            echo '{"ok":true}'
            """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let job = try VerificationRequest(["simless", "up", "--json"], directory: root)
        var messages = [Data]()
        let status = try VerificationCommand.execute(
            job,
            store: store,
            environment: ["HOME": home.url.path, "PATH": home.url.path],
            writeJSON: { messages.append($0) },
            report: { _ in }
        )
        #expect(status == 0)
        #expect(messages == [Data("{\"ok\":true}\n".utf8)])
        #expect(try store.simlessUsage() == 0)
    }

    @Test func preservesNativeExitStatusAndRemovesLimitOverrides() throws {
        let root = try fixture()
        let tool = home.url.appending(component: "simless")
        let script = """
            #!/bin/sh
            test "$PWD" = "$(cd "$EXPECTED" && pwd -P)" || exit 2
            test "$1 $2" = 'test DemoTests/Parser' || exit 3
            test -z "$SIMLESS_DISK_LIMIT_GB" || exit 4
            exit 23
            """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let request = try VerificationRequest(["test", "DemoTests/Parser", "--wait", "0"], directory: root)
        let result = try VerificationCommand.execute(
            request,
            store: store,
            environment: [
                "HOME": home.url.path, "PATH": home.url.path, "SIMLESS_DISK_LIMIT_GB": "140", "EXPECTED": root.path,
            ],
            report: { _ in }
        )
        #expect(result == 23)
        #expect(try store.read().runs.isEmpty)
    }
}
#endif
