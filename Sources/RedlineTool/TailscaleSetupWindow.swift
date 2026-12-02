#if os(macOS)
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Tailscale's Mac app, found through Launch Services.
enum TailscaleApp {
    /// Where the app is, when it is installed.
    static func url() -> URL? {
        TailscaleSetup.macAppIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
    }

    /// Opens Tailscale, where it signs in and turns on.
    static func open() {
        guard let app = url() else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// What Tailscale says about the iPhones on the account, from the command-line tool in its app.
    ///
    /// Needs no admin password. Waits 5 seconds at most; blocks meanwhile.
    static func phones(app: URL) -> TailscaleSetup.Phones {
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/Tailscale")
        process.arguments = ["status", "--json"]
        var environment = ProcessInfo.processInfo.environment
        // Tailscale's command-line docs: runs the app's binary as the command-line tool.
        environment["TAILSCALE_BE_CLI"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .unknown
        }
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: stop)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stop.cancel()
        guard process.terminationStatus == 0 else { return .unknown }
        return TailscaleSetup.phones(inStatus: output)
    }
}

/// What the setup window shows, read every two seconds while it is open.
@MainActor
@Observable
final class TailscaleSetupModel {
    private(set) var mac = TailscaleSetup.Mac.notInstalled
    private(set) var hint = TailscaleSetup.Phones.unknown
    private(set) var phones: [TailscaleSetup.Phone] = []
    private let hub: Hub
    private var timer: Timer?
    private var refreshing: Task<Void, Never>?
    /// When Tailscale's status was last read: every 10 seconds is enough for a hint.
    private var hintReadAt: ContinuousClock.Instant?

    init(hub: Hub) {
        self.hub = hub
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop, so it fires on the main thread.
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        refreshing?.cancel()
        refreshing = nil
    }

    /// Opens the app on the phone to check it, then shows the check under way.
    func check(_ udid: String) {
        hub.checkTailscale(phone: udid)
        refresh()
    }

    private func refresh() {
        guard refreshing == nil else { return }
        let readsHint = hintReadAt.map { $0.duration(to: .now) > .seconds(10) } ?? true
        let hub = hub
        refreshing = Task {
            let loaded = await Self.load(hub: hub, readsHint: readsHint)
            guard !Task.isCancelled else { return }
            refreshing = nil
            if loaded.mac != mac { mac = loaded.mac }
            if loaded.phones != phones { phones = loaded.phones }
            if let newHint = loaded.hint {
                hintReadAt = .now
                if newHint != hint { hint = newHint }
            }
        }
    }

    private nonisolated static let loader = DispatchQueue(label: "Redline.tailscale.loader", qos: .userInitiated)

    /// Reads the hub, the inbox and Tailscale off the main actor.
    @concurrent
    private nonisolated static func load(hub: Hub, readsHint: Bool) async -> (
        mac: TailscaleSetup.Mac, phones: [TailscaleSetup.Phone], hint: TailscaleSetup.Phones?
    ) {
        await withCheckedContinuation { continuation in
            loader.async {
                let status = hub.statusSnapshot()
                let checks = hub.tailscaleChecks()
                let overTailscale = HubWindowModel.readReports(paths: hub.paths).lastReportOverTailscale
                let app = TailscaleApp.url()
                let mac = TailscaleSetup.Mac(isInstalled: app != nil, address: status.remoteHost)
                let phones = status.phones.map {
                    TailscaleSetup.Phone(
                        udid: $0.udid,
                        name: $0.name,
                        status: TailscaleSetup.PhoneStatus(
                            check: checks[$0.udid],
                            lastReportOverTailscale: overTailscale.contains($0.udid)
                        )
                    )
                }
                var hint: TailscaleSetup.Phones?
                if readsHint { hint = mac.isConnected ? app.map(TailscaleApp.phones) ?? .unknown : .unknown }
                continuation.resume(returning: (mac, phones, hint))
            }
        }
    }
}

/// The one setup window, opened from the panel.
///
/// A window rather than the panel, which closes as soon as the person switches to an installer.
@MainActor
enum TailscaleSetupWindow {
    private static var window: NSWindow?
    private static var observer: (any NSObjectProtocol)?

    /// Opens the window, or brings it forward, in front of the other apps.
    static func show(hub: Hub) {
        defer { NSApp.activate() }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = TailscaleSetupModel(hub: hub)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Set up Tailscale"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.contentViewController = NSHostingController(
            rootView: TailscaleSetupView(model: model, close: { [weak window] in window?.close() })
        )
        window.center()
        // queue: .main delivers on the main thread.
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                model.stop()
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                Self.window = nil
            }
        }
        self.window = window
        model.start()
        window.makeKeyAndOrderFront(nil)
    }
}

/// The QR code for a link, drawn by Core Image on this Mac.
enum QRCode {
    /// Black squares on white, about `side` points wide.
    static func image(for link: String, side: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        let scale = max(1, (side / code.extent.width).rounded(.down))
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: image, size: scaled.extent.size)
    }
}

/// The setup window: three steps, each marked done by what Redline sees.
struct TailscaleSetupView: View {
    let model: TailscaleSetupModel
    let close: () -> Void

    /// The green of a check that passed: Apple's system green for dark backgrounds.
    static let green = Color(red: 0.188, green: 0.820, blue: 0.345)
    static let red = Color(red: 1, green: 0.271, blue: 0.227)

    private var allReached: Bool {
        !model.phones.isEmpty && model.phones.allSatisfy { $0.status == .reached }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(allReached ? "Your iPhone can send from anywhere" : "Send reports from anywhere")
                            .font(.title2.weight(.semibold))
                        Text(
                            allReached
                                ? "Reports from cellular or another Wi-Fi network reach this Mac while Redline runs and the Mac is awake."
                                : "Your iPhone reaches this Mac over Tailscale, from cellular or any Wi-Fi network. Each step checks itself."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    macStep
                    phoneStep
                    checkStep
                }
                .padding(24)
            }
            HStack {
                Spacer()
                Button(allReached ? "Done" : "Close", action: close)
                    .keyboardShortcut(allReached ? .defaultAction : .cancelAction)
                    .controlSize(.large)
            }
            .padding(16)
        }
        .frame(width: 520, height: 720)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    // MARK: Steps

    @ViewBuilder private var macStep: some View {
        switch model.mac {
        case .connected(let address):
            DoneStep(title: "Tailscale on this Mac", detail: "Connected · \(address)")
        case .notInstalled:
            StepCard(number: 1, title: "Tailscale on this Mac", state: "Not installed", isCurrent: true) {
                Text("Install Tailscale and sign in. This step turns done when this Mac is connected.")
                HStack(spacing: 16) {
                    Button("Download for Mac") { open(TailscaleSetup.macDownload) }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                    Button("Mac App Store instead") { open(TailscaleSetup.macAppStore) }
                        .buttonStyle(.link)
                }
                Text(
                    "Tailscale recommends its standalone app. Installing it asks for your Mac password and lets Tailscale add a VPN."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        case .off:
            StepCard(number: 1, title: "Tailscale on this Mac", state: "Not connected", isCurrent: true) {
                Text("Tailscale is installed. Open it, sign in and turn it on.")
                Button("Open Tailscale") { TailscaleApp.open() }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
            }
        }
    }

    @ViewBuilder private var phoneStep: some View {
        if !model.mac.isConnected {
            StepCard(number: 2, title: "Tailscale on your iPhone", state: "After step 1", isCurrent: false) {}
        } else if model.hint == .online || model.phones.contains(where: { $0.status == .reached }) {
            DoneStep(title: "Tailscale on your iPhone", detail: "On your account · online")
        } else {
            StepCard(number: 2, title: "Tailscale on your iPhone", state: nil, isCurrent: true) {
                HStack(alignment: .top, spacing: 16) {
                    if let code = QRCode.image(for: TailscaleSetup.iOSAppStore, side: 112) {
                        Image(nsImage: code)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 112, height: 112)
                            .padding(8)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("QR code for Tailscale in the App Store")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Scan this with the iPhone's camera. It opens Tailscale in the App Store.")
                        Text("2. Install it and sign in with the same account as this Mac.")
                        Text("3. Allow the VPN when iOS asks.")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let hint = hintText {
                    Label(hint, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    /// Opens a web link in the person's browser, or the App Store for one of its links.
    private func open(_ link: String) {
        guard let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }

    private var hintText: String? {
        switch model.hint {
        case .unknown: nil
        case .none: "Tailscale on this Mac sees no iPhone on your account yet."
        case .offline: "Tailscale sees an iPhone on your account, but it's offline."
        case .online: "Tailscale sees an iPhone on your account, online."
        }
    }

    @ViewBuilder private var checkStep: some View {
        if !model.mac.isConnected {
            StepCard(number: 3, title: "Check from your app", state: "After step 2", isCurrent: false) {}
        } else if model.phones.isEmpty {
            StepCard(number: 3, title: "Check from your app", state: nil, isCurrent: true) {
                Text("Pair an iPhone with Xcode and run your app on it. Then Redline can check it.")
            }
        } else if allReached {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.phones, id: \.udid) { phone in
                    HStack(spacing: 14) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.black, Self.green)
                            .accessibilityLabel("Works")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Check from your app").font(.headline)
                                Text("Works").font(.callout.weight(.semibold)).foregroundStyle(Self.green)
                            }
                            Text("\(phone.name) reaches this Mac over Tailscale.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("Check again") { model.check(phone.udid) }
                    }
                }
            }
            .padding(16)
            .background(Self.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Self.green, lineWidth: 1.5))
        } else {
            StepCard(number: 3, title: "Check from your app", state: nil, isCurrent: true) {
                Text(
                    "Redline opens your app on the iPhone. The app tries this Mac's Tailscale address and reports back."
                )
                .foregroundStyle(.secondary)
                ForEach(model.phones, id: \.udid) { phone in
                    PhoneCheckRow(phone: phone, hint: model.hint) { model.check(phone.udid) }
                }
            }
        }
    }
}

/// One phone's check in step 3.
private struct PhoneCheckRow: View {
    let phone: TailscaleSetup.Phone
    let hint: TailscaleSetup.Phones
    let check: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                symbol.frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(phone.name).font(.callout.weight(.semibold))
                    Text(state).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                switch phone.status {
                case .checking:
                    EmptyView()
                case .notChecked:
                    Button("Check \(phone.name)", action: check)
                case .reached, .failed:
                    Button("Check again", action: check)
                }
            }
            if case .failed(let failure) = phone.status {
                Text(TailscaleSetup.fix(for: failure, phone: phone.name, phones: hint))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var state: String {
        switch phone.status {
        case .notChecked: "Not checked"
        case .checking: "Opening your app and checking"
        case .reached: "Reaches this Mac over Tailscale"
        case .failed: "Can't reach this Mac over Tailscale"
        }
    }

    @ViewBuilder private var symbol: some View {
        switch phone.status {
        case .notChecked:
            Image(systemName: "circle.dotted").foregroundStyle(.secondary).accessibilityHidden(true)
        case .checking:
            ProgressView().controlSize(.small)
        case .reached:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.black, TailscaleSetupView.green)
                .accessibilityLabel("Works")
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundStyle(TailscaleSetupView.red)
                .accessibilityLabel("Failed")
        }
    }
}

/// A step still to do, or one waiting for an earlier step.
private struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let state: String?
    /// The step to do now: outlined in white, with its number filled.
    let isCurrent: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.callout.weight(.semibold))
                .frame(width: 26, height: 26)
                .foregroundStyle(isCurrent ? Color.black : Color.secondary)
                .background(isCurrent ? Color.white : Color.clear, in: Circle())
                .overlay(Circle().stroke(isCurrent ? Color.clear : Color.white.opacity(0.4), lineWidth: 1.5))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    Spacer(minLength: 0)
                    if let state {
                        Text(state).font(.caption).foregroundStyle(.secondary)
                    }
                }
                content
            }
            .font(.callout)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isCurrent ? Color.white : Color.white.opacity(0.16), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}

/// A step that is done, kept short.
private struct DoneStep: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.title2)
                .accessibilityLabel("Done")
            Text(title).font(.headline)
            Spacer(minLength: 0)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
#endif
