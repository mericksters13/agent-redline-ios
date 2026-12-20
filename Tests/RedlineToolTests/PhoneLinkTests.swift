#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

@Suite(.timeLimit(.minutes(1)))
struct PhoneLinkTests {
    private let temporary = TemporaryFolder("PhoneLinkTests")
    private var paths: HubPaths { HubPaths(root: temporary.url) }
    private let phone = "00000000-0000000000000001"
    private let app = "com.example.app"

    /// Wait for devicectl to finish before draining the hub's status writes.
    private func state(of hub: Hub, after link: PhoneLink) async throws -> String? {
        let status = paths.status
        await link.flush()
        return try await offPool {
            hub.flushWrites()
            return try HubPaths.decoder.decode(HubStatus.self, from: Data(contentsOf: status)).phones.first?.state
        }
    }

    @Test func aPhoneLinkIgnoresUpdatesAfterItsHubGoesAway() async throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        weak var released: Hub?
        let link: PhoneLink
        do {
            let hub = Hub(
                paths: paths,
                devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")),
                apps: [app],
                claudeChats: { [] }
            )
            hub.updateApps(isStarting: true)
            released = hub
            link = PhoneLink(phone: .init(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"), hub: hub)
        }
        try #require(released == nil)
        link.macDidGoOffline()
        link.update(hosts: ["192.168.1.2"], port: 47361, includingNewApps: true)
        await link.flush()
        #expect(!FileManager.default.fileExists(atPath: paths.status.path))
    }

    @Test func aPhoneThatWakesGetsItsAddressWithoutWaitingOutTheDelay() async throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        // Stands in for devicectl: the app is installed, and copying to it works only once the phone is awake.
        let awake = paths.root.appending(path: "awake")
        let devicectl = paths.root.appending(path: "devicectl")
        try """
        #!/bin/sh
        command="$1 $2"
        while [ $# -gt 0 ]; do [ "$1" = "--json-output" ] && output="$2"; shift; done
        case "$command" in
          "device copy") [ -f '\(awake.path)' ] ;;
          "device info") printf '{"result":{"apps":[{"bundleIdentifier":"\(app)"}]}}' > "$output" ;;
          *) exit 1 ;;
        esac
        """.write(to: devicectl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: devicectl.path)
        let hub = Hub(paths: paths, devicectl: Devicectl(executable: devicectl), apps: [app], claudeChats: { [] })
        hub.updateApps(isStarting: true)
        let link = PhoneLink(phone: .init(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"), hub: hub)

        link.update(hosts: ["192.168.1.2"], port: 47361, includingNewApps: true)
        #expect(try await state(of: hub, after: link)?.hasPrefix("Not reachable, trying again in 30 s") == true)
        // The phone wakes long before the 30 seconds are up, and gets its address right away.
        try Data().write(to: awake)
        link.phoneDidWake()
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
    }

    @Test func aReinstalledAppGetsTheAddressAgainAtTheNextDiscovery() async throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        // Stands in for devicectl, noting each call; the phone answers only while it's awake.
        let awake = paths.root.appending(path: "awake")
        let calls = paths.root.appending(path: "calls")
        let captured = paths.root.appending(path: "hub.json")
        let devicectl = paths.root.appending(path: "devicectl")
        try """
        #!/bin/sh
        command="$1 $2"
        noted="$command"
        while [ $# -gt 0 ]; do
          [ "$1" = "--json-output" ] && output="$2"
          [ "$1" = "--destination" ] && noted="$command $2"
          [ "$1" = "--source" ] && source="$2"
          shift
        done
        echo "$noted" >> '\(calls.path)'
        [ -f '\(awake.path)' ] || exit 1
        case "$command" in
          "device copy") cp "$source" '\(captured.path)'; exit 0 ;;
          "device info") printf '{"result":{"apps":[{"bundleIdentifier":"\(app)"}]}}' > "$output" ;;
          *) exit 1 ;;
        esac
        """.write(to: devicectl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: devicectl.path)
        let hub = Hub(paths: paths, devicectl: Devicectl(executable: devicectl), apps: [app], claudeChats: { [] })
        hub.updateApps(isStarting: true)
        let link = PhoneLink(phone: .init(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"), hub: hub)
        func called() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        try Data().write(to: awake)
        link.update(hosts: ["192.168.1.2"], remoteHost: "100.101.2.3", port: 47361, includingNewApps: true)
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
        // The address goes under the new name and, for a build from before the rename, the old one.
        let given = ["device copy " + HubMessage.addressPath, "device copy " + HubMessage.earlierAddressPath]
        #expect(called() == given)
        #expect(
            try HubMessage.decode(HubMessage.Address.self, from: Data(contentsOf: captured)).remoteHost
                == "100.101.2.3"
        )
        // The same address at the next discovery is written again, in case the app lost it.
        link.update(hosts: ["192.168.1.2"], remoteHost: "100.101.2.3", port: 47361, includingNewApps: true)
        await link.flush()
        #expect(called() == given + given)
        // A phone that can't be reached then keeps the address it has, with no retries.
        try FileManager.default.removeItem(at: awake)
        link.update(hosts: ["192.168.1.2"], remoteHost: "100.101.2.3", port: 47361, includingNewApps: true)
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
        #expect(called() == given + given + ["device copy " + HubMessage.addressPath, "device info"])
        // Without a discovery, nothing is written.
        link.update(
            hosts: ["192.168.1.2"],
            remoteHost: "100.101.2.3",
            port: 47361,
            includingNewApps: false
        )
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
        #expect(called().count == 6)
    }

    @Test func aPhoneSaysWhenTheMacIsOffEveryNetwork() async throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        // Stands in for devicectl, noting each call; the phone always answers.
        let calls = paths.root.appending(path: "calls")
        let devicectl = paths.root.appending(path: "devicectl")
        try """
        #!/bin/sh
        echo "$1 $2" >> '\(calls.path)'
        [ "$1 $2" = "device copy" ]
        """.write(to: devicectl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: devicectl.path)
        let hub = Hub(paths: paths, devicectl: Devicectl(executable: devicectl), apps: [app], claudeChats: { [] })
        hub.updateApps(isStarting: true)
        let link = PhoneLink(phone: .init(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"), hub: hub)
        func called() -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").count
        }
        let offline = PhoneState.macOffline.description

        // The hub started with the Mac off every network: the phone is listed, not left out.
        link.macDidGoOffline()
        #expect(try await state(of: hub, after: link) == offline)
        #expect(called() == 0)
        link.update(hosts: ["192.168.1.2"], port: 47361, includingNewApps: true)
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
        // The Mac leaves its network: the phone is no longer shown as ready.
        link.macDidGoOffline()
        #expect(try await state(of: hub, after: link) == offline)
        // Back on the same network, the phone is ready again without being given the address again:
        // the only copies are the first ones, under the new name and the one from before the rename.
        link.update(hosts: ["192.168.1.2"], port: 47361, includingNewApps: false)
        #expect(try await state(of: hub, after: link) == "Ready for \(app)")
        #expect(called() == 2)
    }
}
#endif
