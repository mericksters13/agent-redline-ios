#if os(macOS)
import Foundation

/// Where a report came from, saved next to it in the inbox.
struct ReportSource: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case phone, simulator }

    var kind: Kind
    /// The phone's or simulator's UDID.
    var device: String
    var deviceName: String
    var bundleID: String
    var reportID: String
    var receivedAt: Date
    /// True for a report a phone sent over Tailscale.
    ///
    /// Nil for one sent over the local network or taken from a simulator, and in a source an
    /// earlier hub saved.
    var viaTailscale: Bool? = nil
}
#endif
