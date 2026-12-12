import SwiftUI
@preconcurrency import WatchConnectivity

/// Only a reply from the phone can change the Watch to the confirmed state.
@MainActor
@Observable
final class Counter: NSObject, WCSessionDelegate {
    var count = UserDefaults.standard.integer(forKey: "count")
    var receipt = ""
    private var request = UUID().uuidString

    func start() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        #if os(watchOS)
        // Trigger a real round trip on launch for an unattended demo run.
        for _ in 0..<60 {
            if !receipt.isEmpty || Task.isCancelled { return }
            send()
            try? await Task.sleep(for: .seconds(2))
        }
        #endif
    }

    #if os(watchOS)
    func send() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        let key = request
        // Watch Connectivity delivers replies on its own queue.
        session.sendMessage(["lap": key]) { @Sendable [weak self] reply in
            guard let value = reply["count"] as? Int, reply["lap"] as? String == key else { return }
            Task { @MainActor in
                guard let self, self.request == key else { return }
                self.count = value
                self.receipt = String(key.prefix(6))
            }
        }
    }

    func next() {
        if !receipt.isEmpty {
            request = UUID().uuidString
            receipt = ""
        }
        send()
    }
    #else
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard let key = message["lap"] as? String else {
            replyHandler([:])
            return
        }
        let defaults = UserDefaults.standard
        let value: Int
        if let saved = defaults.object(forKey: key) as? Int {
            value = saved
        } else {
            value = defaults.integer(forKey: "count") + 1
            defaults.set(value, forKey: "count")
            defaults.set(value, forKey: key)
        }
        Task { @MainActor in
            count = value
            receipt = String(key.prefix(6))
        }
        replyHandler(["lap": key, "count": value])
    }
    #endif

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {}
}

@main
struct PairDemoApp: App {
    @State private var counter = Counter()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                #if os(iOS)
                HStack {
                    Label("Lap counter", systemImage: "stopwatch.fill").font(.title2.bold())
                    Spacer()
                    Text("DEMO").font(.caption.bold()).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "figure.run.circle.fill").font(.system(size: 84)).foregroundStyle(.mint)
                Text("Laps from Apple Watch").font(.headline).foregroundStyle(.secondary)
                Text(String(counter.count)).font(.system(size: 112, weight: .bold, design: .rounded))
                if !counter.receipt.isEmpty {
                    Label("Received \(counter.receipt)", systemImage: "checkmark.circle.fill")
                        .font(.title3.monospaced()).foregroundStyle(.mint)
                } else {
                    Text("Waiting for the Watch")
                }
                Spacer()
                Text("Redline  /  iPhone + Watch").font(.footnote.bold()).foregroundStyle(.secondary)
                #else
                Text("Laps").font(.headline).foregroundStyle(.secondary)
                Text(String(counter.count)).font(.system(size: 44, weight: .bold, design: .rounded))
                if !counter.receipt.isEmpty {
                    Label(counter.receipt, systemImage: "checkmark.circle.fill")
                        .font(.headline.monospaced()).foregroundStyle(.mint)
                } else {
                    Text("Waiting for iPhone").font(.footnote)
                }
                Button(counter.receipt.isEmpty ? "Retry" : "Add lap") { counter.next() }.tint(.mint)
                #endif
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .preferredColorScheme(.dark)
            .task { await counter.start() }
        }
    }
}
