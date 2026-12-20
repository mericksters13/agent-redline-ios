#if os(macOS)
import Foundation

/// An installer hint or a paused choice.
///
/// It never authorizes an edit, download, run or send.
struct SetupIntent: Codable, Equatable, Sendable {
    enum Goal: String, Codable, CaseIterable {
        case demo, run, pair, report, phone, track, clean

        var title: String {
            switch self {
            case .demo: "Try the demo"
            case .run: "Run my app"
            case .pair: "Run on two devices"
            case .report: "Send a report"
            case .phone: "Use my iPhone"
            case .track: "Connect an agent"
            case .clean: "Manage cleanup"
            }
        }

        var reports: Bool { self == .report || self == .phone }
        var usesProject: Bool { self == .run || self == .pair || reports }
        var usesSimulator: Bool { self == .demo || self == .run || self == .pair || self == .report }
    }

    var goal: Goal = .demo
    var project: String?
    var scheme: String?
    var primary: SimulatorProfile?
    var companion: SimulatorProfile?
}

extension RunRequest {
    var isSetup: Bool { agent == "Redline" && session == "Setup " + key && UUID(uuidString: key) != nil }
}

extension RunStore {
    var setupPaths: HubPaths { HubPaths(root: root.deletingLastPathComponent()) }

    func takeSetupHint() throws -> SetupIntent? {
        let url = setupPaths.root.appending(component: "onboarding.json")
        guard let data = try StoredFile.read(url) else { return nil }
        let hint = try JSONDecoder().decode(SetupIntent.self, from: data)
        guard hint.project?.hasPrefix("/") != false else { throw RunProblem("Choose a project on this Mac.") }
        try change {
            $0.setupIntent = hint
            $0.setupPending = true
        }
        try FileManager.default.removeItem(at: url)
        return hint
    }

    func saveIntent(_ intent: SetupIntent?) throws {
        try change {
            $0.setupIntent = intent
            $0.setupPending = intent == nil ? nil : true
            $0.setupDismissed = intent == nil ? true : nil
        }
    }

    @concurrent func applyReportSetup(_ edit: SetupProjectEdit, for app: SetupProject) async throws -> RunLedger {
        try edit.apply()
        do {
            return try change { ledger in
                for index in ledger.runs.indices {
                    let run = ledger.runs[index]
                    guard run.request.project == app.project.path || run.request.project == app.appProject.path,
                        (run.phase == .building && run.request.scheme == app.scheme)
                            || (run.phase == .running && run.bundle == app.bundleID)
                    else { continue }
                    ledger.runs[index].needsReportRebuild = true
                }
                return ledger
            }
        } catch {
            try edit.undo()
            throw error
        }
    }

    /// Use an isolated writable copy.
    ///
    /// Never run a project supplied by an installer hint as the demo.
    func copyDemo(from source: URL) throws -> URL {
        let destination = setupPaths.root.appending(path: "Demo/\(UUID().uuidString)")
        let fm = FileManager.default
        let project = "Examples/RedlineDemo/RedlineDemo.xcodeproj"
        guard fm.fileExists(atPath: source.appending(path: project + "/project.pbxproj").path),
            fm.fileExists(atPath: source.appending(component: "Package.swift").path)
        else { throw RunProblem("This copy of Redline is missing the demo. Reinstall the Mac app.") }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: destination)
        return destination.appending(path: project)
    }

    /// Resolve only what the user saw on Run.
    ///
    /// A concurrent settings change needs a new review.
    @concurrent func startSetupRun(
        _ request: RunRequest,
        original: RunLimits,
        suggested: RunLimits,
        demo: URL? = nil
    ) async throws -> SimulatorRun {
        var job = request
        let current = try read()
        guard current.limits == original else { throw RunProblem("The limits changed. Review them before running.") }
        guard suggested.parallel >= job.profiles.count else {
            throw RunProblem("Two devices need two simulator slots.")
        }
        guard let free = freeGB(), free >= suggested.minimumGB else {
            throw RunProblem("Check free space before creating a simulator.")
        }
        if original != suggested { try await saveSetupLimits(suggested, replacing: original) }
        let xcode = RunXcode(store: self)
        try job.validateCombination()
        for profile in try read().neededProfiles(job.profiles) {
            guard let space = freeGB(), space >= suggested.minimumGB else {
                throw RunProblem("Check free space before creating another simulator.")
            }
            _ = try xcode.create(profile)
        }
        if let demo { job.project = try copyDemo(from: demo).path }
        return try self.request(job, wait: 0)
    }

    @concurrent func retrySetupRun(_ request: RunRequest) async throws -> SimulatorRun {
        try self.request(request, wait: 0)
    }

    @concurrent static func installRuntime(watch: Bool) async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcodebuild")
        process.arguments = ["-downloadPlatform", watch ? "watchOS" : "iOS"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RunProblem("Xcode could not install this runtime. Check Xcode Settings under Components.")
        }
    }
}

extension RunLedger {
    func runningAppForReport(_ app: SetupProject) -> SimulatorRun? {
        runs.first {
            $0.phase == .running && $0.request.project == app.project.path && $0.request.scheme == app.scheme
                && $0.bundle == app.bundleID && $0.device != nil && $0.needsReportRebuild != true
        }
    }

    func startingLimits(free: Int?, system: ProcessInfo = .processInfo) -> RunLimits {
        guard setupLimitsReviewed != true, limits == RunLimits(), runs.isEmpty, devices.isEmpty, setupDismissed != true
        else { return limits }
        return limits.suggested(
            memoryGB: Int(system.physicalMemory >> 30),
            cores: system.activeProcessorCount,
            freeGB: free
        )
    }

    func missingDevices(_ wanted: [SimulatorProfile]) -> Int {
        neededProfiles(wanted).count
    }

    func neededProfiles(_ wanted: [SimulatorProfile]) -> [SimulatorProfile] {
        let canStart = simulatorCount + wanted.count <= limits.parallel
        var available = devices.filter { item in
            guard let run = occupant(item.id) else { return true }
            return !canStart && run.phase != .isolated
        }.map(\.profile)
        return wanted.filter { profile in
            guard let index = available.firstIndex(of: profile) else { return true }
            available.remove(at: index)
            return false
        }
    }
}

extension SimulatorProfile {
    func supportsApp(minimum: String, phone: Bool, pad: Bool) -> Bool {
        guard (phone && type.hasPrefix("iPhone-")) || (pad && type.hasPrefix("iPad-")),
            runtime.hasPrefix("iOS-")
        else { return false }
        let components = runtime.dropFirst(4).split(separator: "-").compactMap { Int($0) }
        let required = minimum.split(separator: ".").compactMap { Int($0) }
        let count = max(components.count, required.count)
        for i in 0..<count {
            let actual = i < components.count ? components[i] : 0
            let lower = i < required.count ? required[i] : 0
            if actual != lower { return actual > lower }
        }
        return true
    }
}
#endif
