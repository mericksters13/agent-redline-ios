import SwiftUI

extension View {
    #if REDLINE && canImport(UIKit)
    /// Adds the Redline overlay to this view's scene in Debug builds.
    ///
    /// Attach it once, at the app's root view. A floating button opens pick mode. Drag it
    /// anywhere; it snaps to the nearest screen edge. A screenshot taken in the app is offered
    /// beside the button, ready to send with a note.
    ///
    /// The overlay lives in the first window scene the modifier is attached in. Attaching it
    /// again, in the same scene or another one, has no further effect, and the first
    /// attachment's source file is the one the Mac sees.
    ///
    /// Nothing else is needed: no Info.plist keys, permissions or build settings. In Release
    /// builds, including TestFlight, nothing is installed, unless the app turns on the package's
    /// `TestFlight` trait: then it shows only in a TestFlight install paired with the Mac
    /// (`RedlinePairing`), and never in an App Store install.
    ///
    /// - Parameter sourceFile: Leave it out. The compiler fills it in, and the Mac uses it to
    ///   tell which project folder the app was built from.
    /// - Returns: This view, with the overlay installed behind it.
    public func redline(sourceFile: StaticString = #filePath) -> some View {
        // The path is turned into a string once, when the hook's view is made.
        background(SceneHook(sourceFile: sourceFile).allowsHitTesting(false))
    }
    #else
    /// Returns this view unchanged: Redline is compiled out of this build.
    ///
    /// Inlined so the caller's file path, filled in by the compiler, is optimized away and
    /// not kept in the binary.
    ///
    /// - Parameter sourceFile: Leave it out. Debug builds use it; this build ignores it.
    /// - Returns: This view, unchanged.
    @inlinable
    public func redline(sourceFile: StaticString = #filePath) -> some View { self }
    #endif
}

/// Pairs a build with the Mac from a link, for a build that Xcode's device link can't reach, such as
/// one installed from TestFlight (the package's `TestFlight` trait).
public enum RedlinePairing {
    /// Takes a Redline pairing link (`<the app's URL scheme>://redline/pair?address=…`) that opened
    /// the app. Call it first wherever the app handles its links.
    ///
    /// - Returns: True when the link is Redline's, so the app doesn't treat it as one of its own.
    ///   Always false in a build Redline is compiled out of.
    @MainActor
    @discardableResult
    public static func handle(_ url: URL) -> Bool {
        #if REDLINE && canImport(UIKit)
        guard PairingLink.isPairing(url) else { return false }
        Task { await PairingLink.accept(url) }
        return true
        #else
        return false
        #endif
    }
}
