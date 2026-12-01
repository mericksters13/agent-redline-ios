#if os(macOS)
import Foundation

/// A check that an app on a paired iPhone reaches the Mac over Tailscale.
///
/// The hub opens the app over Xcode's device link, and the app connects to the Mac's Tailscale
/// address. Only Tailscale carries that address, so a local network can't make the check pass.
struct TailscaleCheck: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        /// The hub opened the app and waits for it.
        case checking
        /// The app reached the Mac's Tailscale address and proved it holds its token.
        case reached
        case failed(Failure)
    }

    /// Why a check failed.
    enum Failure: Equatable, Sendable {
        /// The app couldn't reach the Mac's Tailscale address, and said so over a local one.
        case unreachable
        /// The hub opened the app and it never answered.
        ///
        /// Its Redline is older than the check, or it reached the Mac by no route at all.
        case noAnswer
        /// Xcode's device link couldn't open the app, such as on a locked phone or one out of reach.
        case couldNotOpen
        /// No watched app on the phone has the hub's address yet.
        case noApp
    }

    /// The name of the variable the hub sets in the app's environment when it opens it to check,
    /// holding `id`.
    ///
    /// Must match the kit's `HubLink.checkVariable`.
    static let variable = "REDLINE_CHECK_TAILSCALE"

    /// How long the hub waits for an app it opened to answer.
    static let timeout: TimeInterval = 45

    /// Tells this check's answer from an earlier one's.
    var id: String
    /// The app the hub opened, when it found one.
    var bundleID: String?
    var result: Result
    /// When the check started or, once it ended, when it ended.
    var at: Date
}
#endif
