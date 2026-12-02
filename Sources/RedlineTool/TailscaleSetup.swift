#if os(macOS)
import Foundation

/// What the Tailscale setup window and the panel's Tailscale row show, worked out from what the hub
/// and Tailscale say.
enum TailscaleSetup {
    /// Tailscale's standalone Mac app, which Tailscale recommends over the Mac App Store's.
    ///
    /// From https://tailscale.com/download/mac and https://tailscale.com/kb/1065/macos-variants.
    static let macDownload = "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg"
    /// Tailscale in the Mac App Store, the other way to install it.
    static let macAppStore = "https://apps.apple.com/app/tailscale/id1475387142"
    /// Tailscale in the iOS App Store, from https://tailscale.com/kb/1020/install-ios.
    static let iOSAppStore = "https://apps.apple.com/app/tailscale/id1470499037"
    /// Tailscale's Mac apps: the standalone one, then the Mac App Store one.
    static let macAppIDs = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]

    /// Tailscale on this Mac.
    enum Mac: Equatable, Sendable {
        case notInstalled
        /// Installed, with no Tailscale address: signed out, or turned off.
        case off
        case connected(address: String)

        init(isInstalled: Bool, address: String?) {
            if let address {
                self = .connected(address: address)
            } else {
                self = isInstalled ? .off : .notInstalled
            }
        }

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    /// What Tailscale on this Mac says about the iPhones on the same account.
    ///
    /// Only a hint for the fix: Tailscale says its status format can change.
    enum Phones: Equatable, Sendable {
        /// Tailscale's status couldn't be read, or this Mac isn't connected.
        case unknown
        case none
        /// On the account, and none of them online.
        case offline
        case online
    }

    /// Reads the output of `tailscale status --json`.
    ///
    /// Anything unexpected reads as `unknown`.
    static func phones(inStatus data: Data) -> Phones {
        guard let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            status["BackendState"] as? String == "Running"
        else { return .unknown }
        // Tailscale writes null for an account with one device.
        let peers: [String: Any]
        switch status["Peer"] {
        case let found as [String: Any]: peers = found
        case nil, is NSNull: peers = [:]
        default: return .unknown
        }
        let phones = peers.values.compactMap { $0 as? [String: Any] }.filter { $0["OS"] as? String == "iOS" }
        if phones.isEmpty { return .none }
        return phones.contains { $0["Online"] as? Bool == true } ? .online : .offline
    }

    /// Where a paired phone stands, from its latest check and its reports.
    enum PhoneStatus: Equatable, Sendable {
        case notChecked
        case checking
        /// Reached the Mac over Tailscale, at the check or with a report.
        case reached
        case failed(TailscaleCheck.Failure)

        /// The check, when there is one; else a report that came over Tailscale counts as a pass.
        init(check: TailscaleCheck?, lastReportOverTailscale: Bool) {
            switch check?.result {
            case .checking: self = .checking
            case .reached: self = .reached
            case .failed(let failure): self = .failed(failure)
            case nil: self = lastReportOverTailscale ? .reached : .notChecked
            }
        }
    }

    /// What to do about a failed check of the phone named `phone`.
    static func fix(for failure: TailscaleCheck.Failure, phone: String, phones: Phones) -> String {
        switch failure {
        case .couldNotOpen:
            "Redline couldn't open the app on \(phone). Unlock it, keep it on the cable or this Mac's Wi-Fi, then check again."
        case .noApp:
            "No app on \(phone) has this Mac's address yet. Run your app on it from Xcode, then check again."
        case .noAnswer:
            "The app on \(phone) didn't answer. Its Redline may be too old to check. Update the Redline package in your app, run it on the iPhone from Xcode, then check again."
        case .unreachable:
            switch phones {
            case .none:
                "Tailscale on this Mac sees no iPhone on your account. Sign in to Tailscale on \(phone) with the same account as this Mac."
            case .offline:
                "Tailscale is off on \(phone). Open Tailscale on the iPhone and turn it on, then check again."
            case .online, .unknown:
                "Open Tailscale on \(phone). Make sure it is on and uses the same account as this Mac, then check again."
            }
        }
    }

    /// A paired phone, as the row and the window name it.
    struct Phone: Equatable, Sendable {
        var udid: String
        var name: String
        var status: PhoneStatus
    }

    /// The panel's Tailscale row.
    struct Row: Equatable, Sendable {
        enum Action: Equatable, Sendable {
            /// Opens the setup window.
            case setUp
            case openTailscale
            case check(udid: String)
        }

        /// Short, at the row's end.
        var state: String
        /// A line under the title, when the state needs one.
        var detail: String?
        var action: Action?
        var actionTitle: String?
    }

    /// The panel's row: the one thing to do next, if any.
    ///
    /// A failed phone comes first, then one being checked, then one not checked yet.
    static func row(mac: Mac, phones: [Phone]) -> Row {
        switch mac {
        case .notInstalled:
            return Row(
                state: "Not set up",
                detail: "Reports reach this Mac from cellular or another Wi-Fi network. Optional.",
                action: .setUp,
                actionTitle: "Set up Tailscale"
            )
        case .off:
            return Row(
                state: "Off on this Mac",
                detail: "Turn Tailscale on so reports reach this Mac from other networks.",
                action: .openTailscale,
                actionTitle: "Open Tailscale"
            )
        case .connected:
            break
        }
        if let phone = phones.first(where: { if case .failed = $0.status { true } else { false } }) {
            return Row(
                state: "Connected",
                detail: "\(phone.name) can't reach this Mac over Tailscale.",
                action: .setUp,
                actionTitle: "See the fix"
            )
        }
        if let phone = phones.first(where: { $0.status == .checking }) {
            return Row(state: "Connected", detail: "Checking \(phone.name)")
        }
        if let phone = phones.first(where: { $0.status == .notChecked }) {
            return Row(
                state: "Connected",
                detail: "\(phone.name) isn't checked yet.",
                action: .check(udid: phone.udid),
                actionTitle: "Check \(phone.name)"
            )
        }
        switch phones.count {
        case 0: return Row(state: "Connected", detail: "Pair an iPhone with Xcode to check it.")
        case 1: return Row(state: "Connected", detail: "\(phones[0].name) reaches this Mac over Tailscale.")
        default: return Row(state: "Connected", detail: "Every iPhone reaches this Mac over Tailscale.")
        }
    }
}
#endif
