#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct PackageCleanupTests {
    private let temporary = TemporaryFolder("PackageCleanupTests")
    private var store: RunStore { RunStore(HubPaths(root: temporary.url)) }
    private let profile = SimulatorProfile(type: "iPhone-17", runtime: "iOS-26-4")

    private func device() -> ManagedSimulator {
        ManagedSimulator(id: UUID(), name: "Redline " + UUID().uuidString, profile: profile)
    }

    private func reserve(_ phone: ManagedSimulator) throws -> SimulatorRun {
        let job = RunRequest(
            key: UUID().uuidString,
            session: "checks",
            agent: "Redline",
            task: "Test",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: profile
        )
        return try store.change { try $0.claim(job, pressure: nil, preferredDevice: phone.id) }
    }

    private func packages(_ run: SimulatorRun, _ action: String) throws -> URL {
        let args = try RunXcode(store: store).buildArguments(run, [action])
        let index = try #require(args.firstIndex(of: "-derivedDataPath"))
        let output = URL(filePath: args[index + 1])
        #expect(output.path == store.build(run.id).path)
        if let location = args.firstIndex(of: "-clonedSourcePackagesDirPath") {
            return URL(filePath: args[location + 1])
        }
        // Xcode downloads packages even when it only lists destinations.
        return output.appending(path: "SourcePackages")
    }

    @Test(arguments: [true, false])
    func repeatedProbesAndTestsReleaseTheirPrivateBuilds(cleanOnRelease: Bool) throws {
        let phone = device()
        let runtime = "com.apple.CoreSimulator.SimRuntime." + profile.runtime
        let idle = RunXcode.Inventory.Device(
            udid: phone.id,
            name: phone.name,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType." + profile.type,
            dataPath: "/devices/\(phone.id)/data",
            state: "Shutdown",
            isAvailable: true
        )
        try store.change {
            $0.devices = [phone]
            $0.limits.cleanReleased = cleanOnRelease
            $0.limits.cleanLowDisk = !cleanOnRelease
            $0.limits.minimumGB = Int.max
        }
        var checkouts = Set<String>()
        for index in 0..<50 {
            let run = try reserve(phone)
            let succeeds = index >= 35
            let summary = try store.runVerification(
                run,
                boot: {
                    let cache = try packages(run, "-showdestinations")
                    checkouts.insert(cache.path)
                    let git = cache.appending(path: "checkouts/Dependency/.git")
                    try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
                    try Data("probe".utf8).write(to: store.folder(run.id).appending(path: "destinations.log"))
                    return succeeds
                },
                execute: {
                    checkouts.insert(try packages(run, "test").path)
                    try Data([1]).write(to: store.build(run.id).appending(path: "product"))
                    return .tests(1)
                },
                inventory: { .init(runtimes: [], devices: [runtime: [idle]], pairs: [:]) },
                reset: { _, _ in }
            )
            #expect((summary != nil) == succeeds)
        }
        if !cleanOnRelease {
            #expect(try store.read().runs.allSatisfy { !$0.removedBuild && $0.build != nil })
            try store.relieveDisk()
        }
        let runs = try store.read().runs
        #expect(runs.filter { $0.phase == .failed }.count == 35)
        #expect(runs.filter { $0.phase == .finished }.count == 15)
        #expect(runs.allSatisfy { $0.removedBuild && !FileManager.default.fileExists(atPath: store.build($0.id).path) })
        for run in runs {
            let log = store.folder(run.id).appending(path: "destinations.log")
            #expect(try Data(contentsOf: log) == Data("probe".utf8))
        }
        #expect(checkouts.count == 1)
        let cache = try #require(checkouts.first)
        #expect(FileManager.default.fileExists(atPath: cache + "/checkouts/Dependency/.git"))
    }

    @Test(arguments: [true, false])
    func rejectsReplacedPackageDirectories(replaceParent: Bool) throws {
        let phone = device()
        try store.change { $0.devices = [phone] }
        let run = try reserve(phone)
        try store.prepare(run.id)
        let first = try packages(run, "build")
        let directory = replaceParent ? first.deletingLastPathComponent() : first
        let outside = temporary.url.appending(path: "outside")
        let fm = FileManager.default
        try fm.moveItem(at: directory, to: outside)
        try fm.createSymbolicLink(at: directory, withDestinationURL: outside)
        let hinted = URL(filePath: directory.path, directoryHint: .isDirectory)
        #expect(throws: RunProblem.self) { try FileStamp(hinted) }
        #expect(throws: RunProblem.self) { try packages(run, "test") }
    }

    @Test func separateDevicesDoNotShareMutableCheckouts() throws {
        let first = device()
        let second = device()
        try store.change { $0.devices = [first, second] }
        let a = try reserve(first)
        try store.prepare(a.id)
        let one = try packages(a, "build")
        try store.change { $0.runs[0].phase = .running }
        let b = try reserve(second)
        try store.prepare(b.id)
        let two = try packages(b, "build")
        #expect(one.path != two.path)
    }
}
#endif
