#if os(macOS)
import Foundation

extension RunXcode {
    /// A companion comes from the phone product itself.
    ///
    /// Never install a Watch build from another scheme, checkout or reservation.
    struct Product {
        let url: URL
        let bundle: String

        init(in folder: URL, profile: SimulatorProfile, phoneBundle: String? = nil) throws {
            let apps = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            let family = profile.isWatch ? 4 : (profile.type.hasPrefix("iPad") ? 2 : 1)
            guard apps.count == 1, let app = apps.first, try FileStamp(app).isDirectory,
                let info = try PropertyListSerialization.propertyList(
                    from: Data(contentsOf: app.appending(path: "Info.plist")),
                    format: nil
                ) as? [String: Any],
                let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty,
                let families = info["UIDeviceFamily"] as? [Int], families.contains(family),
                info["DTPlatformName"] as? String == (profile.isWatch ? "watchsimulator" : "iphonesimulator")
            else { throw RunProblem("The scheme must build one compatible simulator app for \(profile.label).") }
            let version = profile.runtime.split(separator: "-").dropFirst().joined(separator: ".")
            if let minimum = info["MinimumOSVersion"] as? String,
                version.compare(minimum, options: .numeric) == .orderedAscending
            {
                throw RunProblem("The app needs version \(minimum) or later on \(profile.label).")
            }
            if profile.isWatch {
                let companion = info["WKCompanionAppBundleIdentifier"] as? String
                guard companion == phoneBundle else {
                    throw RunProblem("Use the iPhone scheme that embeds this Watch app and request both simulators.")
                }
            }
            url = app
            bundle = identifier
        }
    }

    /// Require every exact destination in a single response before starting a build.
    ///
    /// Under load, Xcode can return just the generic simulator placeholder on the first query.
    static func checkDestinations(
        _ required: [ManagedSimulator],
        platform: String,
        list: (String) throws -> String
    ) throws {
        for log in ["destinations.log", "destinations-retry.log"] {
            let lines = try list(log).split(separator: "\n").prefix {
                !$0.contains("Ineligible destinations") && !$0.contains("Destinations incompatible with")
            }
            let missing = required.first { device in
                !lines.contains { line in
                    line.contains("platform:\(platform),") && !line.contains("error:")
                        && line.split(separator: ",").contains {
                            $0.trimmingCharacters(in: .whitespaces) == "id:\(device.id.uuidString)"
                        }
                }
            }
            guard let missing else { return }
            if log == "destinations-retry.log" {
                throw RunProblem(
                    "Xcode did not list \(missing.profile.label) for this scheme after two checks. See \(log)."
                )
            }
        }
    }

    private func products(_ run: SimulatorRun, devices: [ManagedSimulator]) throws -> [Product] {
        let primary = run.request.profile
        let platform = primary.isWatch ? "watchOS Simulator" : "iOS Simulator"
        let required = devices.filter { $0.profile.isWatch == primary.isWatch }
        try Self.checkDestinations(required, platform: platform) { log in
            let file = try xcodebuild(run, ["-showdestinations"], log: log)
            return try String(contentsOf: file, encoding: .utf8)
        }
        return try buildProducts(run, devices: devices)
    }

    /// Build for the reserved devices after checking that the scheme lists them.
    func buildProducts(_ run: SimulatorRun, devices: [ManagedSimulator]) throws -> [Product] {
        let primary = run.request.profile
        let platform = primary.isWatch ? "watchOS Simulator" : "iOS Simulator"
        guard let first = devices.first else { throw RunProblem("Missing simulator.") }
        _ = try xcodebuild(
            run,
            [
                "-destination", "platform=\(platform),id=\(first.id.uuidString)", "build",
                "CODE_SIGNING_ALLOWED=NO",
            ],
            log: "build.log"
        )
        let suffix = primary.isWatch ? "watchsimulator" : "iphonesimulator"
        let folder = store.build(run.id).appending(path: "Build/Products/Debug-\(suffix)")
        let app = try Product(in: folder, profile: primary)
        guard let companion = run.request.companion else { return [app] }
        if companion.isWatch {
            let embedded = app.url.appending(path: "Watch")
            guard (try? FileStamp(embedded).isDirectory) == true else {
                throw RunProblem("Choose an iPhone scheme that embeds a Watch app.")
            }
            return [app, try Product(in: embedded, profile: companion, phoneBundle: app.bundle)]
        }
        return [app, try Product(in: folder, profile: companion)]
    }

    struct PairingFailure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    /// Retry only while both members are idle and no other pair owns either one.
    ///
    /// If Xcode created the pair but activation failed, retry activation with the same ID.
    private func pair(_ devices: [ManagedSimulator], run: UUID) throws -> UUID {
        guard devices.count == 2, devices[0].profile.type.hasPrefix("iPhone-"), devices[1].profile.isWatch else {
            throw RunProblem("Pairing requires one iPhone and one Watch.")
        }
        var detail = "Could not pair the requested iPhone and Watch."
        for _ in 0..<2 {
            do {
                let ledger = try store.read()
                guard try ledger.reservation(run, phase: .building) == devices else {
                    throw RunProblem("The reservation changed.")
                }
                let existing = ledger.runs[try ledger.index(run)].pairID
                let before = try inventory()
                try before.checkPairs(devices, expected: existing)
                for member in devices {
                    guard try before.ready(member) else { throw RunProblem("A simulator is already in use.") }
                }
                let id: UUID
                if let existing {
                    id = existing
                } else {
                    let result = try simctl(["pair", devices[1].id.uuidString, devices[0].id.uuidString])
                    guard let created = UUID(uuidString: result) else { throw RunProblem("Xcode returned no pair ID.") }
                    id = created
                    try store.change { state in
                        let i = try state.index(run)
                        guard try state.reservation(run, phase: .building) == devices else {
                            throw RunProblem("The reservation changed.")
                        }
                        state.runs[i].pairID = id
                    }
                }
                let state = try inventory()
                try state.checkPairs(devices, expected: id)
                if state.pairs?[id.uuidString]?.state.hasPrefix("(active,") != true {
                    try simctl(["pair_activate", id.uuidString])
                }
                return id
            } catch {
                detail = error.localizedDescription
            }
        }
        throw PairingFailure(detail: detail)
    }

    func buildAndLaunch(_ run: SimulatorRun, on devices: [ManagedSimulator], booted: inout Set<UUID>) throws -> [String]
    {
        let apps = try products(run, devices: devices)
        let state = try inventory()
        try state.checkPairs(devices, expected: nil)
        for device in devices {
            guard try state.ready(device) else { throw RunProblem("A simulator changed outside Redline.") }
        }
        let pairID = run.request.pairsWatch ? try pair(devices, run: run.id) : nil
        for device in devices {
            let id = device.id.uuidString
            let before = try inventory()
            try before.checkPairs(devices, expected: pairID)
            guard try before.ready(device) else { throw RunProblem("The device is in use outside Redline.") }
            try simctl(["boot", id])
            booted.insert(device.id)
        }
        for device in devices { try simctl(["bootstatus", device.id.uuidString]) }
        let bootedState = try inventory()
        try bootedState.checkPairs(devices, expected: pairID)
        if let pairID, bootedState.pairs?[pairID.uuidString]?.state.hasPrefix("(active,") != true {
            throw RunProblem("Xcode did not activate the requested Watch pair.")
        }
        for (device, app) in zip(devices, apps) {
            guard try bootedState.verified(device).state == "Booted" else { throw RunProblem("Boot failed.") }
            try simctl(["install", device.id.uuidString, app.url.path(percentEncoded: false)])
        }
        for (device, app) in zip(devices, apps) { try simctl(["launch", device.id.uuidString, app.bundle]) }
        return apps.map(\.bundle)
    }
}
#endif
