#if REDLINE && canImport(UIKit)
import StoreKit
import UIKit

/// A pairing link: the Mac's address and the build's token (what Xcode's device link leaves as
/// `hub.json`), for a build that Xcode's device link can't reach, such as one installed from
/// TestFlight.
///
/// The link is `<the app's URL scheme>://redline/pair?address=<hub.json, base64url>`. The app's own
/// link handling passes it to `RedlinePairing.handle(_:)`.
@MainActor
enum PairingLink {
    static func isPairing(_ url: URL) -> Bool {
        url.host() == "redline" && url.path() == "/pair"
    }

    /// Saves the address in the link as `hub.json`, then shows Redline when it may show.
    ///
    /// A Release build saves it only in a sandbox install (TestFlight), so an App Store install
    /// ignores the link.
    static func accept(_ url: URL) async {
        guard
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "address" })?.value,
            let data = Data(base64URLEncoded: value),
            let address = try? HubLink.decode(HubLink.Address.self, from: data),
            address.token != nil
        else {
            Log.hubLink.error("A pairing link without a readable address was ignored")
            return
        }
        #if !REDLINE_DEBUG
        guard await TestFlightGate.isSandboxInstall() else {
            Log.hubLink.notice("A pairing link was ignored: this install isn't a TestFlight install")
            return
        }
        #endif
        let store = ReportStore.standard
        do {
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            try HubLink.encode(address).write(to: store.hubAddressFile, options: .atomic)
        } catch {
            Log.hubLink.error("Couldn't save the paired address: \(error.localizedDescription, privacy: .public)")
            return
        }
        Log.hubLink.notice("Paired with the Mac from a link")
        #if !REDLINE_DEBUG
        await TestFlightGate.installIfAllowed()
        #endif
        DebugSession.shared.refreshHubAddress()
    }
}

#if !REDLINE_DEBUG
/// Whether Redline may show in a Release build (the `TestFlight` trait).
///
/// Both must hold, checked in this order:
/// 1. The Mac's address is here (`hub.json`), left by a pairing link or by Xcode's device link.
///    An install that was never paired never asks StoreKit anything.
/// 2. The App Store signed this install in the sandbox, as it does for TestFlight. An App Store
///    install is signed in production, so Redline never shows there, even after a pairing. App
///    Review also uses the sandbox, but it never has a pairing link.
///
/// Anything that can't be read keeps Redline hidden.
@MainActor
enum TestFlightGate {
    /// The scene and source file that `.redline()` was attached in, kept for a pairing that comes
    /// later.
    private static var waiting: (scene: UIWindowScene, sourceFile: String)?

    static func installWhenAllowed(in scene: UIWindowScene, sourceFile: String) {
        waiting = (scene, sourceFile)
        Task { await installIfAllowed() }
    }

    static func installIfAllowed() async {
        guard let waiting, ReportStore.standard.hubAddress() != nil, await isSandboxInstall() else { return }
        DebugSession.shared.install(in: waiting.scene, sourceFile: waiting.sourceFile)
    }

    static func isSandboxInstall() async -> Bool {
        guard let result = try? await AppTransaction.shared, case let .verified(transaction) = result else {
            return false
        }
        return transaction.environment == .sandbox
    }
}
#endif

extension Data {
    /// Base64url (RFC 4648, section 5), with or without padding.
    init?(base64URLEncoded string: String) {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
#endif
