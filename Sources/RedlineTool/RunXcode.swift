#if os(macOS)
import Foundation

/// Uses the selected Xcode and installed iOS runtimes only.
///
/// Never accepts a user-supplied device identifier for a destructive operation.
struct RunXcode {
    struct Inventory: Decodable {
        struct Runtime: Decodable {
            struct Model: Decodable {
                let identifier: String
                let productFamily: String
            }
            let identifier: String
            let isAvailable: Bool
            let supportedDeviceTypes: [Model]?
        }
        struct Device: Decodable {
            let udid: UUID
            let name: String
            let deviceTypeIdentifier: String?
            let dataPath: String
            var lastUsedAt: String?
            let state: String
            let isAvailable: Bool
        }
        struct Pair: Decodable, Equatable {
            struct Member: Decodable, Equatable { let udid: UUID }
            let phone: Member
            let watch: Member
            let state: String
        }
        let runtimes: [Runtime]
        let devices: [String: [Device]]
        var pairs: [String: Pair]?

        /// Refuse an unrelated pairing even if both managed names and UDIDs are correct.
        func checkPairs(_ members: [ManagedSimulator], expected: UUID?, allowUnpaired: Bool = false) throws {
            guard let pairs else { throw RunProblem("Cannot check simulator pairs.") }
            let ids = members.map(\.id)
            let links = pairs.filter { ids.contains($0.value.phone.udid) || ids.contains($0.value.watch.udid) }
            if links.isEmpty && (expected == nil || allowUnpaired) { return }
            guard let expected, members.count == 2, members[1].profile.isWatch, links.count == 1,
                let pair = links[expected.uuidString], pair.phone.udid == ids[0], pair.watch.udid == ids[1]
            else { throw RunProblem("The simulator pairing changed. Check Xcode before continuing.") }
        }

        var profiles: [SimulatorProfile] {
            runtimes.filter {
                $0.isAvailable
                    && ($0.identifier.hasPrefix(runtimePrefix + "iOS-")
                        || $0.identifier.hasPrefix(runtimePrefix + "watchOS-"))
            }
            .flatMap { runtime in
                (runtime.supportedDeviceTypes ?? []).compactMap { model -> SimulatorProfile? in
                    guard ["iPhone", "iPad", "Apple Watch"].contains(model.productFamily),
                        model.identifier.hasPrefix(typePrefix)
                    else { return nil }
                    return SimulatorProfile(
                        type: String(model.identifier.dropFirst(typePrefix.count)),
                        runtime: String(runtime.identifier.dropFirst(runtimePrefix.count))
                    )
                }
            }
        }

        func ready(_ device: ManagedSimulator) throws -> Bool {
            let actual = try verified(device)
            return actual.state == "Shutdown" && actual.lastUsedAt == device.lastUsedAt
        }

        func verified(_ device: ManagedSimulator) throws -> Device {
            let runtime = runtimePrefix + device.profile.runtime
            guard device.name.hasPrefix("Redline "), UUID(uuidString: String(device.name.dropFirst(8))) != nil,
                let current = devices[runtime]?.first(where: { $0.udid == device.id }),
                current.name == device.name, current.isAvailable,
                current.deviceTypeIdentifier == typePrefix + device.profile.type,
                URL(filePath: current.dataPath).deletingLastPathComponent().lastPathComponent == device.id.uuidString
            else { throw RunProblem("The managed simulator is missing, changed or unavailable. Check Xcode.") }
            return current
        }
    }

    private static let runtimePrefix = "com.apple.CoreSimulator.SimRuntime."
    private static let typePrefix = "com.apple.CoreSimulator.SimDeviceType."
    let store: RunStore

    @discardableResult
    func simctl(_ args: [String]) throws -> String {
        guard
            let output = CommandOutput.run(
                URL(filePath: "/usr/bin/xcrun"),
                ["simctl"] + args,
                timeout: args.first == "bootstatus" ? 300 : 120,
                maximumBytes: 16 * 1024 * 1024
            )
        else { throw RunProblem("Xcode could not complete simctl \(args.first ?? ""). Check Simulator.") }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func inventory() throws -> Inventory {
        try JSONDecoder().decode(Inventory.self, from: Data(simctl(["list", "-j"]).utf8))
    }

    func validate(_ profile: SimulatorProfile) throws {
        guard try inventory().profiles.contains(profile)
        else { throw RunProblem("Choose an installed model and runtime from redline sim catalog.") }
    }

    func create(_ profile: SimulatorProfile) throws -> ManagedSimulator {
        try validate(profile)
        let name = "Redline " + UUID().uuidString
        let text = try simctl(["create", name, Self.typePrefix + profile.type, Self.runtimePrefix + profile.runtime])
        guard let id = UUID(uuidString: text) else { throw RunProblem("Xcode returned no simulator ID.") }
        var device = ManagedSimulator(id: id, name: name, profile: profile)
        let created = try inventory().verified(device)
        guard created.state == "Shutdown" else { throw RunProblem("New simulator is busy.") }
        device.lastUsedAt = created.lastUsedAt
        try store.change { $0.devices.append(device) }
        return device
    }

    /// Direct process arguments only.
    ///
    /// Keep build logs outside the output directory that cleanup can remove.
    func xcodebuild(_ run: SimulatorRun, _ args: [String], log: String) throws -> URL {
        let output = store.folder(run.id).appending(component: log)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcodebuild")
        process.currentDirectoryURL = URL(filePath: run.request.project).deletingLastPathComponent()
        process.arguments = try buildArguments(run, args)
        try Self.runBuildProcess(process, output: output)
        return output
    }

    /// Keep package checkouts outside disposable DerivedData.
    ///
    /// Xcode resolves packages even for -showdestinations.
    /// Only one reservation owns a given device.
    func buildArguments(_ run: SimulatorRun, _ args: [String]) throws -> [String] {
        guard let device = run.device else { throw RunProblem("No simulator is reserved for this build.") }
        let packages = store.root.appending(component: "Packages", directoryHint: .notDirectory)
        let cache = packages.appending(component: device.uuidString, directoryHint: .notDirectory)
        guard try FileStamp(store.root).isDirectory else { throw RunProblem("Invalid run folder.") }
        for directory in [packages, cache] {
            let path = directory.path(percentEncoded: false)
            guard mkdir(path, 0o700) == 0 || errno == EEXIST, try FileStamp(directory).isDirectory else {
                throw RunProblem("Cannot open the simulator's package cache.")
            }
        }
        let request = run.request
        let project = URL(filePath: request.project)
        return [
            project.pathExtension == "xcworkspace" ? "-workspace" : "-project", request.project,
            "-scheme", request.scheme, "-configuration", "Debug", "-derivedDataPath",
            store.build(run.id).path(percentEncoded: false),
            "-clonedSourcePackagesDirPath", cache.path(percentEncoded: false),
        ] + args
    }

    /// Give large builds time to finish.
    ///
    /// Stop only the process this run launched, and only after its log has
    /// stopped growing for the entire interval.
    static func runBuildProcess(
        _ process: Process,
        output: URL,
        idleLimit: TimeInterval = 30 * 60,
        grace: TimeInterval = 5
    ) throws {
        let log = output.lastPathComponent
        guard FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil)
        else { throw RunProblem("Cannot write the build log.") }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        var deadline = ContinuousClock.now + .seconds(idleLimit)
        var size: off_t = 0
        while exited.wait(timeout: .now() + min(1, idleLimit / 4)) == .timedOut {
            var info = stat()
            if fstat(handle.fileDescriptor, &info) == 0, size != info.st_size {
                size = info.st_size
                deadline = .now + .seconds(idleLimit)
            }
            if !process.isRunning { break }
            guard ContinuousClock.now >= deadline else { continue }
            process.terminate()
            if exited.wait(timeout: .now() + grace) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + grace)
            }
            throw RunProblem("Xcode stopped producing output. See \(log) in the run folder.")
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw RunProblem("Xcode failed. See \(log) in the run folder.")
        }
    }

    func snapshot(_ run: SimulatorRun, member: UUID) throws -> Data {
        let ledger = try store.read()
        let devices = try ledger.reservation(run.id, phase: .running)
        let state = try inventory()
        try state.checkPairs(devices, expected: run.pairID)
        guard let device = devices.first(where: { $0.id == member }),
            try state.verified(device).state == "Booted"
        else { throw RunProblem("This simulator is no longer running.") }
        let image = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: image) }
        try simctl(["io", device.id.uuidString, "screenshot", image.path(percentEncoded: false)])
        guard try store.read().reservation(run.id, phase: .running) == devices else {
            throw RunProblem("The reservation changed.")
        }
        return try Data(contentsOf: image)
    }
}

extension RunStore {
    /// Preserve an independent copy even when the report hub is offline.
    ///
    /// Never follow a link supplied by the app.
    ///
    /// A retry writes a new archive and never overwrites the first.
    @discardableResult
    func saveReports(from data: URL, run: UUID, device: UUID? = nil) throws -> Int {
        var saved = 0
        try checkFolder(run)
        let manager = FileManager.default
        let applications = data.appending(path: "Containers/Data/Application")
        let archive = reports(run).appending(component: UUID().uuidString)
        func directory(_ path: URL) throws -> Bool {
            var info = stat()
            if lstat(path.path(percentEncoded: false), &info) != 0 {
                if errno == ENOENT { return false }
                throw RunProblem("Cannot inspect pending reports.")
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw RunProblem("Unexpected link in the report path.") }
            return true
        }
        guard try directory(data) else { throw RunProblem("Cannot find simulator data.") }
        let containers = data.appending(path: "Containers")
        guard try directory(containers), try directory(containers.appending(path: "Data")),
            try directory(applications)
        else { return 0 }
        // Unsent annotations live beside reports. Keep them out of the hub's delivery scan.
        let folders = ReportFolder.paths + [HubMessage.kitFolder + "/draft", HubMessage.earlierKitFolder + "/draft"]
        for app in try manager.contentsOfDirectory(at: applications, includingPropertiesForKeys: nil) {
            guard try directory(app) else { continue }
            paths: for (index, folder) in folders.enumerated() {
                var source = app
                for component in folder.split(separator: "/") {
                    source = source.appending(component: String(component))
                    if try !directory(source) { continue paths }
                }
                guard SimulatorWatcher.holdsOnlyFilesAndFolders(source) else {
                    throw RunProblem("Check the report folder for links, special files or unreadable content.")
                }
                if try !directory(reports(run)) {
                    try manager.createDirectory(at: reports(run), withIntermediateDirectories: false)
                }
                if try !directory(archive) {
                    try manager.createDirectory(at: archive, withIntermediateDirectories: false)
                }
                let prefix = device?.uuidString ?? "device"
                let suffix = "\(index)-\(source.lastPathComponent)"
                let target = archive.appending(component: "\(prefix)-\(app.lastPathComponent)-\(suffix)")
                try manager.copyItem(at: source, to: target)
                let count = try manager.contentsOfDirectory(atPath: target.path(percentEncoded: false)).count
                saved += source.lastPathComponent == "draft" ? min(1, count) : count
            }
        }
        return saved
    }
}
#endif
