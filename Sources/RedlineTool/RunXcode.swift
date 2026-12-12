#if os(macOS)
import Foundation

/// Uses the selected Xcode and installed iOS runtimes only.
///
/// Never infers ownership from a
/// display name or accepts a user-supplied device identifier for a destructive operation.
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
        let runtimes: [Runtime]
        let devices: [String: [Device]]

        var profiles: [SimulatorProfile] {
            runtimes.filter { $0.isAvailable && $0.identifier.hasPrefix(runtimePrefix + "iOS-") }
                .flatMap { runtime in
                    (runtime.supportedDeviceTypes ?? []).compactMap { model -> SimulatorProfile? in
                        guard ["iPhone", "iPad"].contains(model.productFamily), model.identifier.hasPrefix(typePrefix)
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
    private func simctl(_ args: [String]) throws -> String {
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
        else { throw RunProblem("Choose an installed iPhone or iPad combination from redline sim catalog.") }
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
    private func xcodebuild(_ run: SimulatorRun, _ args: [String], log: String) throws -> URL {
        let output = store.folder(run.id).appending(component: log)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcodebuild")
        let request = run.request
        let project = URL(filePath: request.project)
        process.currentDirectoryURL = project.deletingLastPathComponent()
        process.arguments =
            [
                project.pathExtension == "xcworkspace" ? "-workspace" : "-project", request.project,
                "-scheme", request.scheme, "-configuration", "Debug", "-derivedDataPath",
                store.build(run.id).path(percentEncoded: false),
            ] + args
        guard FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil)
        else { throw RunProblem("Cannot write the build log.") }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RunProblem("Xcode failed. See \(log) in the run folder.") }
        return output
    }

    func buildAndLaunch(_ run: SimulatorRun, on device: ManagedSimulator, booted: inout Bool) throws -> String {
        let id = device.id.uuidString
        let list = try xcodebuild(run, ["-showdestinations"], log: "destinations.log")
        let destinations =
            try String(contentsOf: list, encoding: .utf8).components(separatedBy: "Ineligible destinations").first ?? ""
        guard
            destinations.split(separator: "\n").contains(where: {
                $0.contains("iOS Simulator") && $0.contains("id:\(id)") && !$0.contains("error:")
            })
        else { throw RunProblem("The scheme does not offer this simulator as a destination.") }
        _ = try xcodebuild(
            run,
            ["-destination", "platform=iOS Simulator,id=\(id)", "build", "CODE_SIGNING_ALLOWED=NO"],
            log: "build.log"
        )
        let products = store.build(run.id).appending(path: "Build/Products/Debug-iphonesimulator")
        let apps = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first, try FileStamp(app).isDirectory,
            let info = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: app.appending(path: "Info.plist")),
                format: nil
            ) as? [String: Any],
            let bundle = info["CFBundleIdentifier"] as? String, !bundle.isEmpty,
            let families = info["UIDeviceFamily"] as? [Int],
            families.contains(device.profile.type.hasPrefix("iPad") ? 2 : 1)
        else { throw RunProblem("The scheme must build one Debug app for this device family.") }
        guard try inventory().ready(device) else { throw RunProblem("The device changed outside Redline.") }
        try simctl(["boot", id])
        booted = true
        try simctl(["bootstatus", id])
        try simctl(["install", id, app.path(percentEncoded: false)])
        try simctl(["launch", id, bundle])
        return bundle
    }

    func snapshot(_ run: SimulatorRun) throws -> Data {
        let ledger = try store.read()
        guard let device = ledger.devices.first(where: { $0.id == run.device }),
            let owner = ledger.occupant(device.id), owner.id == run.id, owner.phase == .running,
            try inventory().verified(device).state == "Booted"
        else { throw RunProblem("This simulator is no longer running.") }
        let image = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: image) }
        try simctl(["io", device.id.uuidString, "screenshot", image.path(percentEncoded: false)])
        guard try store.read().occupant(device.id)?.id == run.id else { throw RunProblem("The reservation changed.") }
        return try Data(contentsOf: image)
    }

    /// Stop writers, preserve all kit reports (including drafts) and then erase only that UDID.
    ///
    /// A failure to inspect or copy evidence must prevent the erase.
    func reset(_ device: ManagedSimulator, run: UUID) throws {
        let id = device.id.uuidString
        let current = try inventory().verified(device)
        if current.state == "Booted" { try simctl(["shutdown", id]) }
        let stopped = try inventory().verified(device)
        guard stopped.state == "Shutdown" else { throw RunProblem("The device is still busy.") }
        try store.saveReports(from: URL(filePath: stopped.dataPath), run: run)
        guard try inventory().verified(device).state == "Shutdown" else { throw RunProblem("The device restarted.") }
        try simctl(["erase", id])
        let erased = try inventory().verified(device)
        guard erased.state == "Shutdown" else { throw RunProblem("Cannot confirm reset.") }
        try store.change { ledger in
            guard let i = ledger.devices.firstIndex(where: { $0.id == device.id }),
                let owner = ledger.occupant(device.id), owner.id == run, owner.phase == .resetting
            else { throw RunProblem("The device reservation changed.") }
            ledger.devices[i].lastUsedAt = erased.lastUsedAt
        }
    }
}

extension RunStore {
    /// Preserve an independent copy even when the report hub is offline.
    ///
    /// Never follow a link supplied by the app.
    ///
    /// A retry writes a new archive and never overwrites the first.
    func saveReports(from data: URL, run: UUID) throws {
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
        else { return }
        for app in try manager.contentsOfDirectory(at: applications, includingPropertiesForKeys: nil) {
            guard try directory(app) else { continue }
            paths: for (index, folder) in ReportFolder.paths.enumerated() {
                var source = app
                for component in folder.split(separator: "/") {
                    source = source.appending(component: String(component))
                    if try !directory(source) { continue paths }
                }
                guard SimulatorWatcher.holdsOnlyFilesAndFolders(source) else {
                    throw RunProblem("Cannot safely copy a report.")
                }
                if try !directory(reports(run)) {
                    try manager.createDirectory(at: reports(run), withIntermediateDirectories: false)
                }
                if try !directory(archive) {
                    try manager.createDirectory(at: archive, withIntermediateDirectories: false)
                }
                try manager.copyItem(at: source, to: archive.appending(component: "\(app.lastPathComponent)-\(index)"))
            }
        }
    }
}
#endif
