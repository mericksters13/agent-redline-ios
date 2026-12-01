#if REDLINE && canImport(UIKit)
import SwiftUI
import UIKit

/// What takes touches while Redline is idle; everywhere else, touches go to the app.
enum TouchableArea: Hashable {
    case floatingButton
    /// A suggested screenshot and its buttons.
    case suggestion
}

/// Redline's own window, above the app.
///
/// Touches pass through to the app except while Redline is active or on the floating button.
/// Screenshots are drawn from the app's windows only, so nothing in this window ever appears in
/// them.
final class OverlayWindow: UIWindow {
    var claimsAllTouches = false
    /// Where each area that takes touches while Redline is idle sits.
    ///
    /// Only the round button inside the floating button's frame takes touches, so a tap in a
    /// corner of the frame reaches the app underneath.
    var touchableRects: [TouchableArea: CGRect] = [:]
    var onLayout: ((_ window: OverlayWindow) -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let isTouchable = touchableRects.contains { area, frame in
            area == .floatingButton
                ? FloatingButtonPlacement.buttonContains(point, frame: frame) : frame.contains(point)
        }
        guard claimsAllTouches || isTouchable else { return nil }
        return super.hitTest(point, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?(self)
    }
}

/// Finds the window scene the app's root view lives in and installs Redline there.
struct SceneHook: UIViewRepresentable {
    /// The project file that attached the kit, filled in by the compiler at the call site.
    let sourceFile: StaticString

    func makeUIView(context: Context) -> HookView { HookView(sourceFile: "\(sourceFile)") }
    func updateUIView(_ uiView: HookView, context: Context) {}

    final class HookView: UIView {
        private let sourceFile: String

        init(sourceFile: String) {
            self.sourceFile = sourceFile
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, !(window is OverlayWindow), let scene = window.windowScene else { return }
            #if REDLINE_DEBUG
            DebugSession.shared.install(in: scene, sourceFile: sourceFile)
            #else
            TestFlightGate.installWhenAllowed(in: scene, sourceFile: sourceFile)
            #endif
        }
    }
}
#endif
