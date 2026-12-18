#if os(macOS)
import AppKit
import SwiftUI
import UserNotifications

/// One dashboard for normal launches, the Dock and the menu bar shortcut.
@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let hub: Hub
    private let background: Bool
    let model: RunModel
    let connections: HubWindowModel
    private(set) var window: NSWindow?
    private(set) var shortcut: NSStatusItem?
    private var quitting = false

    init(hub: Hub, background: Bool) {
        self.hub = hub
        self.background = background
        model = RunModel(store: RunStore(hub.paths))
        connections = HubWindowModel(hub: hub)
    }

    func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = self
        withExtendedLifetime(self) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image
        item.button?.toolTip = "Open Redline"
        item.button?.target = self
        item.button?.action = #selector(showDashboard)
        shortcut = item
        if !background { showDashboard() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Let report deliveries finish without blocking the main thread.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        let hub = hub
        DispatchQueue.global(qos: .userInitiated).async {
            hub.stop()
            // AppKit waits in a nested run loop. The main dispatch queue may still be handling Quit.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }

    @objc func showDashboard() {
        guard !quitting else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        let dashboard = window ?? makeWindow()
        if dashboard.isMiniaturized { dashboard.deminiaturize(nil) }
        dashboard.makeKeyAndOrderFront(nil)
        model.dashboardVisible = dashboard.occlusionState.contains(.visible)
        NSApp.activate()
    }

    private func makeWindow() -> NSWindow {
        let root = RunDashboard(model: model, connections: connections)
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = "Redline"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = .fullScreenPrimary
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        window.setFrameAutosaveName("Redline Dashboard")
        window.delegate = self
        self.window = window
        return window
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        model.dashboardVisible = window.occlusionState.contains(.visible)
        if !model.dashboardVisible { connections.stopRefreshing() }
    }

    func windowWillClose(_ notification: Notification) {
        model.dashboardVisible = false
        connections.stopRefreshing()
        window?.contentViewController = nil
        window = nil
    }

    @objc private func navigate(_ sender: NSMenuItem) {
        guard window?.attachedSheet == nil, let page = RunModel.Page(rawValue: sender.title) else { return }
        guard !model.showingSetup else { return }
        model.page = page
        showDashboard()
    }

    @objc private func openInbox() { model.openInbox() }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return submenu
        }
        let app = menu("Redline")
        app.addItem(
            withTitle: "About Redline",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Redline", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        .keyEquivalentModifierMask = [.command, .option]
        app.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Redline", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("File")
        file.addItem(withTitle: "Open Inbox", action: #selector(openInbox), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = menu("View")
        for (index, page) in RunModel.Page.allCases.enumerated() {
            view.addItem(withTitle: page.rawValue, action: #selector(navigate(_:)), keyEquivalent: String(index + 1))
                .target = self
        }
        view.addItem(.separator())
        view.addItem(
            withTitle: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        .keyEquivalentModifierMask = [.command, .control]
        let windows = menu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Show Dashboard", action: #selector(showDashboard), keyEquivalent: "0").target = self
        windows.addItem(
            withTitle: "Bring All to Front",
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }
}

/// The menu bar icon: the app icon's phone with a marked element and its note number, as a
/// template image the menu bar tints for light and dark.
private enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let badge = CGRect(x: 10.5, y: 1.2, width: 6, height: 6)
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            // The phone and its marked element, cut back around the badge so the two stay apart.
            context.saveGState()
            context.addRect(CGRect(x: 0, y: 0, width: 18, height: 18))
            context.addEllipse(in: badge.insetBy(dx: -1.3, dy: -1.3))
            context.clip(using: .evenOdd)
            context.setLineWidth(1.5)
            context.addPath(
                CGPath(
                    roundedRect: CGRect(x: 4.5, y: 1.25, width: 9, height: 15.5),
                    cornerWidth: 2.8,
                    cornerHeight: 2.8,
                    transform: nil
                )
            )
            context.strokePath()
            context.addPath(
                CGPath(
                    roundedRect: CGRect(x: 6.3, y: 7, width: 5.4, height: 3.4),
                    cornerWidth: 1,
                    cornerHeight: 1,
                    transform: nil
                )
            )
            context.fillPath()
            context.restoreGState()
            context.fillEllipse(in: badge)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Redline"
        return image
    }()
}

/// Shows Redline's notifications while the app is in front too, such as when the dashboard is open.
///
/// Without it, macOS hands them to the app and shows nothing.
final class ForegroundNotifications: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// The notification center keeps its delegate weakly, so this one stays for the app's life.
    static let shared = ForegroundNotifications()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}

/// The running hub used by report windows.
///
/// Set by `redline app` before the app starts, on the main actor.
@MainActor
enum HubAppContext {
    static var hub: Hub!
}
#endif
