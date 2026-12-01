#if os(macOS)
import AppKit
import SwiftUI

/// Xcode's command-line tool for paired devices.
///
/// Every call starts a short-lived process and reads its JSON result.
struct Devicectl: Sendable {
    let executable: URL

    /// Finds `devicectl` through `xcrun` once.
    static func locate() -> Devicectl? {
        guard let result = try? run(URL(filePath: "/usr/bin/xcrun"), arguments: ["--find", "devicectl"]),
            result.status == 0,
            let path = String(data: result.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !path.isEmpty
        else { return nil }
        return Devicectl(executable: URL(filePath: path))
    }

    /// A paired iPhone or iPad.
    struct Phone: Equatable, Sendable {
        var udid: String
        var name: String
        var model: String
    }

    /// The iPhones and iPads paired with this Mac, reachable or not.
    ///
    /// Throws when devicectl fails or prints something this tool can't read.
    func pairedPhones() throws -> [Phone] {
        struct Response: Decodable {
            struct Result: Decodable { var devices: [Device] }
            struct Device: Decodable {
                struct Hardware: Decodable {
                    var udid: String?
                    var platform: String?
                    var reality: String?
                    var marketingName: String?
                }
                struct Properties: Decodable { var name: String? }
                struct Connection: Decodable { var pairingState: String? }
                var hardwareProperties: Hardware?
                var deviceProperties: Properties?
                var connectionProperties: Connection?
            }
            var result: Result
        }
        let response: Response = try runJSON(["list", "devices"])
        return response.result.devices.compactMap { device in
            guard let hardware = device.hardwareProperties, hardware.platform == "iOS", hardware.reality == "physical",
                device.connectionProperties?.pairingState == "paired", let udid = hardware.udid
            else { return nil }
            return Phone(udid: udid, name: device.deviceProperties?.name ?? udid, model: hardware.marketingName ?? "")
        }
    }

    /// Whether an app is on a phone, as far as devicectl can tell.
    enum Installation: Equatable {
        case installed
        case notInstalled
        /// The phone can't be reached right now, or devicectl's answer couldn't be read.
        case unreachable
    }

    /// Whether the app is on the phone.
    func installation(of bundleID: String, on udid: String) -> Installation {
        struct Response: Decodable {
            struct Result: Decodable { var apps: [App] }
            struct App: Decodable { var bundleIdentifier: String? }
            var result: Result
        }
        guard
            let response: Response = try? runJSON(["device", "info", "apps", "--device", udid, "--bundle-id", bundleID])
        else { return .unreachable }
        return response.result.apps.contains { $0.bundleIdentifier == bundleID } ? .installed : .notInstalled
    }

    /// Writes a small file into an app's data container on the phone, creating its folders.
    func write(_ data: Data, to path: String, of bundleID: String, on udid: String) -> Bool {
        let file = FileManager.default.temporaryDirectory.appending(path: "redline-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try data.write(to: file)
        } catch {
            return false
        }
        return
            (try? Self.run(
                executable,
                arguments: [
                    "device", "copy", "to", "--device", udid, "--domain-type", "appDataContainer",
                    "--domain-identifier", bundleID, "--source", file.path, "--destination", path, "--quiet",
                ]
            ))?.status == 0
    }

    /// Opens an app on the phone, quitting it first if it runs, with `environment` added to the
    /// app's environment.
    ///
    /// devicectl passes on its own variables that start with `DEVICECTL_CHILD_`, without that
    /// start. Returns nil once the app is open, else why it couldn't be opened, such as on a locked
    /// phone, one Xcode's device link can't reach, or one without the app.
    func launch(_ bundleID: String, on udid: String, environment: [String: String]) -> String? {
        var variables = ProcessInfo.processInfo.environment
        for (name, value) in environment { variables["DEVICECTL_CHILD_" + name] = value }
        let arguments = ["device", "process", "launch", "--device", udid, "--terminate-existing", "--quiet", bundleID]
        let result: (status: Int32, output: Data)
        do {
            result = try Self.run(executable, arguments: arguments, environment: variables, includingErrors: true)
        } catch {
            return "devicectl didn't start: \(error.localizedDescription)"
        }
        guard result.status != 0 else { return nil }
        // Quiet, devicectl writes only its error: the first line says what went wrong.
        let text = String(decoding: result.output, as: UTF8.self)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "devicectl exited with \(result.status)" : line
    }

    /// Runs devicectl and decodes the JSON it writes.
    ///
    /// Throws when it can't start, fails, or writes something that doesn't decode.
    private func runJSON<T: Decodable>(_ arguments: [String]) throws -> T {
        let file = FileManager.default.temporaryDirectory.appending(path: "redline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try Self.run(executable, arguments: arguments + ["--json-output", file.path, "--quiet"])
        guard result.status == 0 else { throw DevicectlError.failed(status: result.status) }
        return try Self.decoder.decode(T.self, from: Data(contentsOf: file))
    }

    private static let decoder = JSONDecoder()

    /// Why a devicectl call gave nothing to read.
    enum DevicectlError: Error {
        case failed(status: Int32)
    }

    /// Runs a command and returns its exit status and standard output.
    ///
    /// `includingErrors` adds its standard error to the output. Throws when it can't start.
    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        includingErrors: Bool = false
    ) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = includingErrors ? pipe : FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}
#endif
