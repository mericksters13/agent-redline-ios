#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import RedlineTool

struct HubTests {
    private let temporary = TemporaryFolder("HubTests")
    private var paths: HubPaths { HubPaths(root: temporary.url) }
    private let phone = "00000000-0000000000000001"
    private let app = "com.example.app"

    /// A hub that's never started: no listener, no simulators, no devicectl.
    private func hub() throws -> Hub {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        return Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/true")),
            apps: [app],
            claudeChats: { [] }
        )
    }

    /// The random values of a connection the tests make offers on.
    private let nonces = HubMessage.Nonces(app: "a", hub: "h")

    /// An offer with the proof an app holding `token` makes on that connection.
    private func offer(token: String, reports: [HubMessage.Offer.Report]) -> HubMessage.Offer {
        HubMessage.Offer(
            device: phone,
            bundleID: app,
            proof: HubMessage.proof(.app, token: token, nonces: nonces),
            reports: reports
        )
    }

    @Test func onlySafeNamesBecomeFiles() {
        #expect(Hub.isSafeName("20261004-031600"))
        #expect(Hub.isSafeName("screen-1.jpg"))
        for name in ["", ".hidden", "../escape", "a/b", "a b", "~home"] {
            #expect(!Hub.isSafeName(name), "\(name) should be turned down")
        }
    }

    @Test func tokensMatchOnlyWhenEqual() {
        #expect(Hub.constantTimeEquals("abc123", "abc123"))
        #expect(!Hub.constantTimeEquals("abc123", "abc124"))
        #expect(!Hub.constantTimeEquals("abc", "abc123"))
        #expect(Hub.constantTimeEquals("", ""))
    }

    @Test func anAppStaysWatchedAfterItsLastChatCloses() throws {
        let hub = try hub()
        let other = "com.example.other"
        let chat = ChatSession(paths: paths, folder: paths.root, extraApps: [other], agent: "test", startsHub: false)
        chat.register()
        hub.updateApps(isStarting: true)
        #expect(hub.apps.contains(other))
        chat.unregister()
        hub.updateApps(isStarting: true)
        #expect(hub.apps.contains(other))
    }

    @Test func aTokenOutlivesTheHub() throws {
        let first = try hub()
        let token = first.issueToken(device: phone, bundleID: app)
        // Files are written on the hub's writer queue.
        first.flushWrites()
        #expect(token.count == 64)
        #expect(try hub().issueToken(device: phone, bundleID: app) == token)
        let permissions = try FileManager.default.attributesOfItem(atPath: paths.tokens.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test func anUnreadableStateFileIsMovedAsideNotWrittenOver() throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: paths.state)
        let hub = try hub()
        // Filing a report saves the state.
        let source = ReportSource(
            kind: .phone,
            device: phone,
            deviceName: "Test iPhone",
            bundleID: app,
            reportID: "20261004-031600",
            receivedAt: .now
        )
        try hub.receive(source) { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        hub.flushWrites()
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.hub.path)
        let aside = try #require(names.first { $0.hasPrefix("state-unreadable-") && $0.hasSuffix(".json") })
        #expect(try Data(contentsOf: paths.hub.appending(path: aside)) == Data("not json".utf8))
        // A fresh state.json was written beside it.
        #expect(names.contains("state.json"))
    }

    @Test func aReportWhoseSourceCantBeSavedIsNotFiled() throws {
        let hub = try hub()
        let source = ReportSource(
            kind: .phone,
            device: phone,
            deviceName: "Test iPhone",
            bundleID: app,
            reportID: "20261004-031600",
            receivedAt: .now
        )
        // The copy works, but source.json can't be written: a folder is in its place.
        #expect(throws: (any Error).self) {
            try hub.receive(source) { destination in
                try FileManager.default.createDirectory(
                    at: destination.appending(path: "source.json"),
                    withIntermediateDirectories: true
                )
            }
        }
        let inbox = paths.inbox.appending(path: app)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).isEmpty)
        // Not counted as delivered, so it's offered again.
        #expect(
            hub.reportIDsToCopy(
                device: phone,
                bundleID: app,
                finished: [FinishedReport(id: "20261004-031600", finishedAt: Date.now)]
            ) == ["20261004-031600"]
        )
        // Queued writes land before the test's folder is removed.
        hub.flushWrites()
    }

    @Test func aPhoneNoLongerPairedLeavesTheStatus() async throws {
        let hub = try hub()
        let kept = Devicectl.Phone(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro")
        let unpaired = Devicectl.Phone(udid: "00000000-0000000000000002", name: "Old iPhone", model: "iPhone 15")
        hub.phoneDidChange(kept, state: .ready(apps: [app]))
        hub.phoneDidChange(unpaired, state: .ready(apps: [app]))
        hub.forgetPhones(except: [phone])
        #expect(hub.statusSnapshot().phones.map(\.udid) == [phone])

        // A link whose phone was unpaired stops trying, and so never reports the phone again.
        let link = PhoneLink(phone: unpaired, hub: hub)
        await withCheckedContinuation { done in link.unpair { done.resume() } }
        link.update(hosts: ["192.168.1.2"], port: 47361, includingNewApps: true)
        link.phoneDidWake()
        await withCheckedContinuation { done in link.unpair { done.resume() } }
        #expect(hub.statusSnapshot().phones.map(\.udid) == [phone])
        hub.flushWrites()
    }

    @Test func reportsSentBeforeTheHubSetTheAppUpAreTakenNotJustSettled() throws {
        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        // Sent a day before any Mac gave the app its address, offered now that one has.
        let early = offer(
            token: token,
            reports: [.init(id: "20261003-120000", finishedAt: Date.now.addingTimeInterval(-86_400))]
        )
        let first = hub.answerNow(early, nonces: nonces)
        #expect(first.want == ["20261003-120000"])
        // Not confirmed until the hub has it.
        #expect(first.delivered.isEmpty)
        try hub.storeNow(
            HubMessage.Upload(id: "20261003-120000", files: ["report.json": Data("{}".utf8)]),
            offeredIn: early
        )
        #expect(hub.answerNow(early, nonces: nonces).delivered == ["20261003-120000"])
        hub.flushWrites()
    }

    @Test func aReportSentOverTailscaleSaysSoInThePanel() throws {
        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        let local = HubMessage.Offer.Report(id: "20261004-120000", finishedAt: .now)
        let remote = HubMessage.Offer.Report(id: "20261004-130000", finishedAt: .now)
        let offered = offer(token: token, reports: [local, remote])
        try hub.storeNow(HubMessage.Upload(id: local.id, files: ["report.json": Data("{}".utf8)]), offeredIn: offered)
        var read = HubWindowModel.readReports(paths: paths)
        #expect(read.rows.map(\.viaTailscale) == [false])
        #expect(read.lastReportOverTailscale.isEmpty)

        try hub.storeNow(
            HubMessage.Upload(id: remote.id, files: ["report.json": Data("{}".utf8)]),
            offeredIn: offered,
            viaTailscale: true
        )
        read = HubWindowModel.readReports(paths: paths)
        // Newest first.
        #expect(read.rows.map(\.viaTailscale) == [true, false])
        #expect(read.lastReportOverTailscale == [phone])
        hub.flushWrites()
    }

    /// A Tailscale check with the proof an app holding `token` makes on the tests' connection.
    private func check(token: String, id: String = "c1", reached: Bool) -> HubMessage.CheckRequest {
        HubMessage.CheckRequest(
            kind: "check",
            device: phone,
            bundleID: app,
            proof: HubMessage.proof(.app, token: token, nonces: nonces),
            id: id,
            reached: reached
        )
    }

    @Test func aTailscaleCheckPassesOnlyWhenTheAppCameOverTailscale() throws {
        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        #expect(
            hub.checkArrived(check(token: token, reached: true), nonces: nonces, overTailscale: true).refused == nil
        )
        #expect(hub.tailscaleChecks()[phone]?.result == .reached)
        #expect(hub.tailscaleChecks()[phone]?.bundleID == app)

        // Said over a local address: the Mac's Tailscale address didn't answer.
        _ = hub.checkArrived(check(token: token, id: "c2", reached: false), nonces: nonces, overTailscale: false)
        #expect(hub.tailscaleChecks()[phone]?.result == .failed(.unreachable))
        // A local connection can't pass, whatever the app says.
        _ = hub.checkArrived(check(token: token, id: "c3", reached: true), nonces: nonces, overTailscale: false)
        #expect(hub.tailscaleChecks()[phone]?.result == .failed(.unreachable))
        hub.flushWrites()
    }

    @Test func aTailscaleCheckWithoutTheTokensProofIsTurnedDown() throws {
        let hub = try hub()
        _ = hub.issueToken(device: phone, bundleID: app)
        let reply = hub.checkArrived(check(token: "not the token", reached: true), nonces: nonces, overTailscale: true)
        #expect(reply.refused != nil)
        #expect(hub.tailscaleChecks().isEmpty)
        hub.flushWrites()
    }

    @Test func aPhoneWithNoAppSetUpFailsItsCheckAtOnce() throws {
        let hub = try hub()
        hub.checkTailscale(phone: phone)
        #expect(hub.tailscaleChecks()[phone]?.result == .failed(.noApp))
        hub.flushWrites()
    }

    @Test func aPhoneThatCantBeReachedFailsItsCheck() async throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        // devicectl fails to open the app, as on a locked phone.
        let hub = Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")),
            apps: [app],
            claudeChats: { [] }
        )
        hub.phoneDidChange(
            Devicectl.Phone(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"),
            state: .ready(apps: [app])
        )
        hub.checkTailscale(phone: phone)
        for _ in 0..<50 where hub.tailscaleChecks()[phone]?.result == .checking {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(hub.tailscaleChecks()[phone]?.result == .failed(.couldNotOpen))
        hub.flushWrites()
    }

    @Test func aCheckUnderWayIsLeftToFinish() throws {
        let hub = try hub()
        hub.phoneDidChange(
            Devicectl.Phone(udid: phone, name: "Test iPhone", model: "iPhone 17 Pro"),
            state: .ready(apps: [app])
        )
        // devicectl is /usr/bin/true: the app opens, and its answer is awaited.
        hub.checkTailscale(phone: phone)
        let first = try #require(hub.tailscaleChecks()[phone])
        #expect(first.result == .checking)
        #expect(first.bundleID == app)
        hub.checkTailscale(phone: phone)
        #expect(hub.tailscaleChecks()[phone]?.id == first.id)
        // The app's answer ends it.
        let token = hub.issueToken(device: phone, bundleID: app)
        _ = hub.checkArrived(check(token: token, id: first.id, reached: true), nonces: nonces, overTailscale: true)
        #expect(hub.tailscaleChecks()[phone]?.result == .reached)
        hub.flushWrites()
    }

    @Test func reportsReceivedInTheSameSecondShowNewestFirst() throws {
        let hub = try hub()
        let second = Date(timeIntervalSince1970: 1_791_000_000)
        // Named so that their names sort the other way from when they arrived.
        for (id, offset) in [("b-first", 0.2), ("a-second", 0.7)] {
            let source = ReportSource(
                kind: .phone,
                device: phone,
                deviceName: "Test iPhone",
                bundleID: app,
                reportID: id,
                receivedAt: second.addingTimeInterval(offset)
            )
            try hub.receive(source) {
                try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
            }
        }
        let rows = HubWindowModel.readReports(paths: paths).rows
        #expect(rows.map(\.folder.lastPathComponent) == ["a-second-00000001", "b-first-00000001"])
        hub.flushWrites()
    }

    /// Sources already read are kept between refreshes; a report filed since still shows.
    @Test func aRefreshListsReportsFiledSinceTheLastOne() throws {
        let hub = try hub()
        func file(_ id: String) throws {
            let source = ReportSource(
                kind: .phone,
                device: phone,
                deviceName: "Test iPhone",
                bundleID: app,
                reportID: id,
                receivedAt: Date()
            )
            try hub.receive(source) {
                try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
            }
        }
        try file("first")
        #expect(HubWindowModel.readReports(paths: paths).rows.map(\.folder.lastPathComponent) == ["first-00000001"])
        try file("second")
        #expect(
            HubWindowModel.readReports(paths: paths).rows.map(\.folder.lastPathComponent) == [
                "second-00000001", "first-00000001",
            ]
        )
        hub.flushWrites()
    }

    @Test func onlyNetworkAddressesCountAsANetwork() {
        func ipv6(_ text: String) -> in6_addr {
            var address = in6_addr()
            #expect(inet_pton(AF_INET6, text, &address) == 1)
            return address
        }
        #expect(Hub.isOnNetwork(ipv6("2001:db8::1")))
        #expect(Hub.isOnNetwork(ipv6("fd12:3456:789a::1")))
        // Every interface that's up has one of these, network or not.
        #expect(!Hub.isOnNetwork(ipv6("fe80::1")))
        #expect(!Hub.isOnNetwork(ipv6("febf::1")))
        #expect(!Hub.isOnNetwork(ipv6("::")))
        func ipv4(_ text: String) -> in_addr {
            var address = in_addr()
            #expect(inet_pton(AF_INET, text, &address) == 1)
            return address
        }
        #expect(Hub.isOnNetwork(ipv4("192.168.1.2")))
        #expect(Hub.isOnNetwork(ipv4("10.0.0.5")))
        // Self-assigned when no DHCP server answers: phones on the Wi-Fi can't reach it.
        #expect(!Hub.isOnNetwork(ipv4("169.254.10.20")))
        #expect(!Hub.isOnNetwork(ipv4("0.0.0.0")))
        // On a network, the `.local` name is last, after any IPv4 address.
        let hosts = Hub.addresses()
        #expect(hosts.isEmpty || hosts.last?.hasSuffix(".local") == true)
    }

    @Test func chatsOpenTheNewestInstalledCopyOfTheMenuBarApp() throws {
        func install(_ folder: String, builtAt date: Date) throws -> URL {
            let app = paths.root.appending(path: "\(folder)/Redline.app", directoryHint: .isDirectory)
            let program = app.appending(path: "Contents/MacOS/redline")
            try FileManager.default.createDirectory(
                at: program.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: program)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: program.path)
            return app
        }
        let home = try install("home/Applications", builtAt: Date.now.addingTimeInterval(-86_400))
        let system = try install("Applications", builtAt: .now)
        let trashed = try install(".Trash", builtAt: Date.now.addingTimeInterval(60))
        let trashedOnAnotherVolume = try install(
            "Volumes/External/.Trashes/501",
            builtAt: Date.now.addingTimeInterval(120)
        )
        let missing = paths.root.appending(path: "Elsewhere/Redline.app", directoryHint: .isDirectory)
        // Installed in ~/Applications first, then in /Applications: the later install opens.
        #expect(HubProcess.newestApp(among: [home, system, trashed, trashedOnAnotherVolume, missing]) == system)
        #expect(HubProcess.newestApp(among: [home, missing]) == home)
        #expect(HubProcess.newestApp(among: [missing]) == nil)
    }

    @Test func anOpenClaudeChatsAppIsWatched() throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        let project = paths.root.appending(path: "claude-project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "targets:\n  App:\n    settings:\n      PRODUCT_BUNDLE_IDENTIFIER: com.example.claude\n"
            .write(to: project.appending(path: "project.yml"), atomically: true, encoding: .utf8)
        let session = ClaudeSessions.Session(id: "s1", folder: project.path, socket: "/tmp/none", updatedAt: .now)
        let hub = Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/true")),
            apps: [],
            claudeChats: { [session] }
        )
        hub.updateApps(isStarting: true)
        #expect(hub.apps == ["com.example.claude"])
        // Claude Code runs no hooks: the app is noted for it, so it stays watched once the chat closes.
        #expect(ProjectHistory.all(paths)["com.example.claude"]?.agent == "claude")
    }

    @Test func aClaudeChatActiveSinceAnotherAgentsIsNotedAsTheLastUsed() throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        let project = paths.root.appending(path: "claude-project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "targets:\n  App:\n    settings:\n      PRODUCT_BUNDLE_IDENTIFIER: com.example.claude\n"
            .write(to: project.appending(path: "project.yml"), atomically: true, encoding: .utf8)
        let codex = ChatRecord(
            id: "codex-t1",
            agent: "codex",
            folder: project.path,
            bundleIDs: ["com.example.claude"],
            pid: getpid(),
            registeredAt: .now,
            lastActiveAt: .now
        )
        try ProjectHistory.note(codex, paths: paths)
        let devicectl = Devicectl(executable: URL(filePath: "/usr/bin/true"))
        // A Claude chat last active before the Codex chat registered doesn't take its place.
        let earlier = ClaudeSessions.Session(
            id: "s1",
            folder: project.path,
            socket: "/tmp/none",
            updatedAt: Date(timeIntervalSinceNow: -60)
        )
        Hub(paths: paths, devicectl: devicectl, apps: [], claudeChats: { [earlier] }).updateApps(isStarting: true)
        #expect(ProjectHistory.all(paths)["com.example.claude"]?.agent == "codex")
        // One active since does.
        let later = ClaudeSessions.Session(
            id: "s1",
            folder: project.path,
            socket: "/tmp/none",
            updatedAt: Date(timeIntervalSinceNow: 1)
        )
        Hub(paths: paths, devicectl: devicectl, apps: [], claudeChats: { [later] }).updateApps(isStarting: true)
        #expect(ProjectHistory.all(paths)["com.example.claude"]?.agent == "claude")
    }

    @Test func chatsNotingTheirAppsAtOnceKeepEachOthers() {
        let paths = self.paths
        // Each stands in for a chat's own process: the file lock is per open file, not per process.
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let chat = ChatRecord(
                id: "c\(index)",
                agent: "test",
                folder: "/p\(index)",
                bundleIDs: ["com.example.app\(index)"],
                pid: getpid(),
                registeredAt: .now,
                lastActiveAt: .now
            )
            #expect(throws: Never.self) { try ProjectHistory.note(chat, paths: paths) }
        }
        #expect(ProjectHistory.all(paths).count == 40)
    }

    @Test func aSimulatorReportWithALinkIsNotTaken() throws {
        let files = FileManager.default
        let folder = paths.root.appending(path: "copied", directoryHint: .isDirectory)
        try files.createDirectory(at: folder.appending(path: "draft"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "report.json"))
        try Data("# Hi".utf8).write(to: folder.appending(path: "draft/report.md"))
        #expect(SimulatorWatcher.holdsOnlyFilesAndFolders(folder))
        // A link to a file elsewhere on the Mac, at any depth.
        try files.createSymbolicLink(
            atPath: folder.appending(path: "draft/new-chat-output.jsonl").path,
            withDestinationPath: "/etc/hosts"
        )
        #expect(!SimulatorWatcher.holdsOnlyFilesAndFolders(folder))
        try files.removeItem(at: folder.appending(path: "draft/new-chat-output.jsonl"))
        // A hard link shares the file it names, so writing to it writes there.
        let outside = paths.root.appending(path: "outside.txt")
        try Data("secret".utf8).write(to: outside)
        try files.linkItem(at: outside, to: folder.appending(path: "report.md"))
        #expect(!SimulatorWatcher.holdsOnlyFilesAndFolders(folder))
        try files.removeItem(at: folder.appending(path: "report.md"))
        #expect(SimulatorWatcher.holdsOnlyFilesAndFolders(folder))
        // The report folder itself a link.
        let linked = paths.root.appending(path: "linked")
        try files.createSymbolicLink(at: linked, withDestinationURL: folder)
        #expect(!SimulatorWatcher.holdsOnlyFilesAndFolders(linked))
    }

    @Test func aReportArrivingTwiceAtOnceIsFiledOnce() throws {
        let hub = try hub()
        let source = ReportSource(
            kind: .phone,
            device: phone,
            deviceName: "Test iPhone",
            bundleID: app,
            reportID: "20261004-031600",
            receivedAt: .now
        )
        let failures = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 8) { attempt in
            do {
                try hub.receive(source) { destination in
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                    try Data("{\"attempt\":\(attempt)}".utf8).write(to: destination.appending(path: "report.json"))
                }
            } catch {
                failures.withLock { $0 += 1 }
            }
        }
        #expect(failures.withLock { $0 } == 0)
        let folder = paths.inbox.appending(path: app, directoryHint: .isDirectory)
        let name = Inbox.folderName(reportID: source.reportID, device: phone)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [name])
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: name).path).sorted() == [
                "report.json", "source.json",
            ]
        )
        hub.flushWrites()
        let state = try HubPaths.decoder.decode([String: SourceState].self, from: Data(contentsOf: paths.state))
        #expect(state["\(phone)|\(app)"]?.delivered == [source.reportID])
    }

    @Test func theStatusNamesTheAppsGivenOnTheCommandLine() throws {
        // The menu bar app taking over from this hub reads these and keeps watching them.
        #expect(try hub().statusSnapshot().fixedApps == [app])
    }

    @Test func anOfferWithoutTheRightTokenIsTurnedDown() throws {
        let hub = try hub()
        _ = hub.issueToken(device: phone, bundleID: app)
        let answer = hub.answerNow(
            offer(token: "guess", reports: [.init(id: "20261004-031600", finishedAt: .now)]),
            nonces: nonces
        )
        #expect(answer.refused != nil)
        #expect(answer.want.isEmpty)
        // An app this hub never gave an address to is turned down too.
        let stranger = HubMessage.Offer(device: "someone", bundleID: app, proof: "x", reports: [])
        #expect(hub.answerNow(stranger, nonces: nonces).refused != nil)
        // Queued writes land before the test's folder is removed.
        hub.flushWrites()
    }

    @Test func eachSideProvesItHoldsTheTokenWithoutSendingIt() throws {
        // The kit makes exactly these proofs; see the kit's HubLinkTests.
        #expect(
            HubMessage.proof(.app, token: "secret", nonces: nonces)
                == "4401046e18c86d9341f3fd816d12b80347958cf02338a89bfd5ec2f8a335a707"
        )
        #expect(
            HubMessage.proof(.hub, token: "secret", nonces: nonces)
                == "f4a6ae4aee48255a3141214cd10e0808b632de322c281bd5a839403249bc7c0a"
        )

        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        let challenge = hub.challenge(
            HubMessage.Hello(kind: "hello", device: phone, bundleID: app, nonce: "a"),
            nonce: "h"
        )
        #expect(challenge.refused == nil)
        #expect(challenge.proof == HubMessage.proof(.hub, token: token, nonces: nonces))
        #expect(challenge.proof?.contains(token) == false)
        // An app this hub never gave an address to gets no proof.
        let stranger = hub.challenge(
            HubMessage.Hello(kind: "hello", device: "someone", bundleID: app, nonce: "a"),
            nonce: "h"
        )
        #expect(stranger.proof == nil)
        #expect(stranger.refused != nil)

        // A build with a newer kit starts the menu bar app's update; one with the same kit, an older
        // one or none doesn't, and neither does an app this hub doesn't know.
        let newer = Mutex<[String]>([])
        hub.whenKitIsNewer = { kit in newer.withLock { $0.append(kit) } }
        for kit in ["99.0.0", Update.version, "0.0.1", nil] {
            _ = hub.challenge(
                HubMessage.Hello(kind: "hello", device: phone, bundleID: app, nonce: "a", version: kit),
                nonce: "h"
            )
        }
        _ = hub.challenge(
            HubMessage.Hello(kind: "hello", device: "someone", bundleID: app, nonce: "a", version: "99.0.0"),
            nonce: "h"
        )
        #expect(newer.withLock { $0 } == ["99.0.0"])

        let reports: [HubMessage.Offer.Report] = [.init(id: "20261004-031600", finishedAt: .now)]
        #expect(hub.answerNow(offer(token: token, reports: reports), nonces: nonces).refused == nil)
        // A proof from another connection, such as one seen on the network, isn't taken.
        let other = HubMessage.Nonces(app: "a", hub: "other")
        #expect(hub.answerNow(offer(token: token, reports: reports), nonces: other).refused != nil)
        // Nor the hub's own proof sent back.
        let reflected = HubMessage.Offer(device: phone, bundleID: app, proof: challenge.proof ?? "", reports: [])
        #expect(hub.answerNow(reflected, nonces: nonces).refused != nil)
        let ask = HubMessage.ChatsRequest(
            kind: "chats",
            device: phone,
            bundleID: app,
            proof: challenge.proof ?? "",
            sourceFile: nil
        )
        #expect(hub.chatsNow(ask, nonces: nonces).refused != nil)
        hub.flushWrites()
    }

    @Test func theHubAsksOnlyForNewReportsAndFilesThemWhole() throws {
        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        let old = HubMessage.Offer.Report(id: "20261002-135144", finishedAt: Date.now.addingTimeInterval(-86_400))
        let new = HubMessage.Offer.Report(id: "20261004-031600", finishedAt: .now)
        let offered = offer(token: token, reports: [old, new])
        // The old one was sent before this hub set the app up, and is still waiting for a Mac.
        try hub.storeNow(HubMessage.Upload(id: old.id, files: ["report.json": Data("{}".utf8)]), offeredIn: offered)
        let answer = hub.answerNow(offered, nonces: nonces)
        #expect(answer.refused == nil)
        #expect(answer.want == ["20261004-031600"])
        #expect(answer.delivered == ["20261002-135144"])

        // Unsafe file names and reports without their report.json are turned down.
        #expect(throws: Hub.FilingError.unusableUpload) {
            try hub.storeNow(
                HubMessage.Upload(id: new.id, files: ["../escape.jpg": Data([1]), "report.json": Data("{}".utf8)]),
                offeredIn: offered
            )
        }
        #expect(throws: Hub.FilingError.unusableUpload) {
            try hub.storeNow(HubMessage.Upload(id: new.id, files: ["screen-1.jpg": Data([1])]), offeredIn: offered)
        }

        let files = [
            "report.json": Data("{}".utf8), "report.md": Data("# Report".utf8), "screen-1.jpg": Data([0xFF, 0xD8]),
        ]
        try hub.storeNow(HubMessage.Upload(id: new.id, files: files), offeredIn: offered)
        let folder = paths.inbox.appending(path: "\(app)/20261004-031600-00000001", directoryHint: .isDirectory)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == [
                "report.json", "report.md", "screen-1.jpg", "source.json",
            ]
        )
        // Offered again, it's on the Mac now.
        let again = hub.answerNow(offered, nonces: nonces)
        #expect(again.want.isEmpty)
        #expect(Set(again.delivered) == ["20261002-135144", "20261004-031600"])
        // Queued writes land before the test's folder is removed.
        hub.flushWrites()
    }

    @Test func aHubThatNeverStartedLeavesTheRunningHubsFileAlone() throws {
        // Another hub runs and holds `hub.pid`; this one stops, such as on a signal, without
        // having started.
        let hub = try hub()
        try Data("12345".utf8).write(to: paths.pid)
        hub.stop()
        #expect(try String(contentsOf: paths.pid, encoding: .utf8) == "12345")
    }

    @Test func aStoppedHubHasSavedWhatItFiledAndTakesNoMore() throws {
        let hub = try hub()
        let token = hub.issueToken(device: phone, bundleID: app)
        let first = HubMessage.Offer.Report(id: "20261004-031600", finishedAt: .now)
        let second = HubMessage.Offer.Report(id: "20261004-031700", finishedAt: .now)
        let offered = offer(token: token, reports: [first, second])
        _ = hub.answerNow(offered, nonces: nonces)
        try hub.storeNow(HubMessage.Upload(id: first.id, files: ["report.json": Data("{}".utf8)]), offeredIn: offered)
        hub.stop()
        let saved = try HubPaths.decoder.decode([String: SourceState].self, from: Data(contentsOf: paths.state))
        #expect(saved.values.flatMap(\.delivered) == [first.id])
        // An upload that arrives after the stop is offered again to the next hub.
        #expect(throws: Hub.FilingError.stopping) {
            try hub.storeNow(
                HubMessage.Upload(id: second.id, files: ["report.json": Data("{}".utf8)]),
                offeredIn: offered
            )
        }
        let folder = paths.inbox.appending(path: "\(app)/20261004-031700-00000001", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
#endif
