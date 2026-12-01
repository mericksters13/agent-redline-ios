#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct HubWindowModelTests {
    private let temporary = TemporaryFolder("HubWindowModelTests")
    private var root: URL { temporary.url }
    private var paths: HubPaths { HubPaths(root: root.appending(path: "hub-root", directoryHint: .isDirectory)) }

    /// A report in the inbox, as the hub files it.
    private func report(
        _ id: String,
        at date: Date,
        deviceName: String = "Test iPhone",
        device: String = "00000000-0000000000000001"
    ) throws -> URL {
        let listing: [String: Any] = [
            "app": ["name": "Example"],
            "screens": [["images": [["file": "screen-1.jpg", "notes": [1]]]]],
            "items": [
                ["number": 2, "title": "History", "note": "", "attachments": ["note-2.jpg"]],
                [
                    "number": 1, "title": "Log milestone", "note": "Too plain", "attachments": [String](),
                    "element": ["identifier": "today.milestones", "label": "Log milestone", "role": "Button"],
                ],
            ],
        ]
        return try fileInboxReport(
            "\(id)-\(device.suffix(8))",
            in: paths,
            listing: listing,
            deviceName: deviceName,
            device: device,
            receivedAt: date
        )
    }

    @Test func reportsShowWhereTheyWentNewestFirst() throws {
        let older = try report("20261004-090000", at: Date(timeIntervalSince1970: 1_791_000_000))
        let newer = try report("20261004-120000", at: Date(timeIntervalSince1970: 1_791_010_000))
        try ChatDelivery.save(.init(agent: .claude, chat: "s-1", title: "Untitled session", kind: .sent), in: newer)
        try ChatDelivery.save(
            .init(agent: nil, chat: nil, title: "2 chats work in wt; pick one on the phone", kind: .waiting),
            in: older
        )

        let rows = HubWindowModel.readReports(paths: paths).rows
        #expect(rows.map(\.folder) == [newer, older])
        #expect(rows[0].agent == "Claude Code")
        #expect(rows[0].chat == "Untitled session")
        #expect(!rows[0].isWaiting)
        #expect(rows[0].thumbnail == newer.appending(path: "screen-1.jpg"))
        // Notes in their numbers' order, with the element's name.
        #expect(
            rows[0].notes == [
                .init(number: 1, text: "Log milestone: Too plain"), .init(number: 2, text: "History: No note"),
            ]
        )
        #expect(rows[1].isWaiting)
        #expect(rows[1].chat == "2 chats work in wt; pick one on the phone")
    }

    @Test func onlyTheNewestReportsAreShown() throws {
        for minute in 0..<5 {
            _ = try report(
                "20261004-09\(minute)000",
                at: Date(timeIntervalSince1970: 1_791_000_000 + Double(minute) * 60)
            )
        }
        let rows = HubWindowModel.readReports(paths: paths, limit: 2).rows
        #expect(
            rows.map(\.receivedAt) == [
                Date(timeIntervalSince1970: 1_791_000_240), Date(timeIntervalSince1970: 1_791_000_180),
            ]
        )
    }

    @Test func devicesKeepTheirLastReportWhenAnotherFillsTheList() throws {
        let quiet = Date(timeIntervalSince1970: 1_791_000_000)
        _ = try report("20261004-080000", at: quiet, deviceName: "Quiet iPhone", device: "00000000-0000000000000002")
        for minute in 0..<3 {
            _ = try report("20261004-09\(minute)000", at: quiet.addingTimeInterval(TimeInterval(60 * (minute + 1))))
        }

        let (rows, lastReport, _) = HubWindowModel.readReports(paths: paths, limit: 2)
        #expect(rows.count == 2)
        #expect(!rows.contains { $0.device == "Quiet iPhone" })
        #expect(lastReport["00000000-0000000000000002"] == quiet)
        #expect(lastReport["00000000-0000000000000001"] == quiet.addingTimeInterval(180))
    }

    @Test func aChatThatTakesAWaitingReportShowsOverTheWait() throws {
        let waiting = try report("20261004-110000", at: Date.now)
        try ChatDelivery.save(
            .init(agent: nil, chat: nil, title: "2 chats work in wt; pick one on the phone", kind: .waiting),
            in: waiting
        )
        #expect(HubWindowModel.destination(of: waiting, codexDatabase: nil).isWaiting)
        let claim = Claim(chat: "started-claude-1", agent: "claude", folder: "/repo/wt", claimedAt: .now + 5)
        try HubPaths.encoder.encode(claim).write(to: waiting.appending(path: Inbox.claimFile))
        let taken = HubWindowModel.destination(of: waiting, codexDatabase: nil)
        #expect(taken.agent == "Claude Code")
        #expect(taken.chat == "New chat in wt")
        #expect(!taken.isWaiting)

        // A report sent to a chat keeps the hub's record, which names the chat best.
        let sent = try report("20261004-113000", at: Date.now)
        try HubPaths.encoder.encode(Claim(chat: "claude-s-1", agent: "claude", folder: "/repo/wt", claimedAt: .now))
            .write(to: sent.appending(path: Inbox.claimFile))
        try ChatDelivery.save(.init(agent: .claude, chat: "s-1", title: "Untitled session", kind: .sent), in: sent)
        #expect(HubWindowModel.destination(of: sent, codexDatabase: nil).chat == "Untitled session")
    }

    @Test func aClaimInTheSameSecondAsItsDeliveryStillShows() throws {
        let folder = try report("20261004-133000", at: Date.now)
        let delivered = Date(timeIntervalSince1970: 1_791_120_672.1)
        var delivery = ChatDelivery(agent: .codex, chat: "c-1", title: "Fix the chart", kind: .nextMessage)
        delivery.deliveredAt = delivered
        try ChatDelivery.save(delivery, in: folder)
        let claim = Claim(chat: "codex-c-1", agent: "codex", folder: "/repo/wt", claimedAt: delivered + 0.5)
        try HubPaths.encoder.encode(claim).write(to: folder.appending(path: Inbox.claimFile))
        #expect(!HubWindowModel.destination(of: folder, codexDatabase: nil).isWaiting)
        // In the same millisecond, or dated a moment before the wait it came after, the claim still
        // shows.
        for offset in [0.0002, -0.01] {
            let taken = Claim(chat: "codex-c-1", agent: "codex", folder: "/repo/wt", claimedAt: delivered + offset)
            try HubPaths.encoder.encode(taken).write(to: folder.appending(path: Inbox.claimFile))
            let destination = HubWindowModel.destination(of: folder, codexDatabase: nil)
            #expect(destination.agent == "Codex")
            #expect(destination.chat == "wt")
            #expect(!destination.isWaiting)
        }
        // Dates saved before milliseconds were kept still read.
        let older = Data(#"{"agent":"claude","chat":"c","claimedAt":"2026-10-04T13:31:12Z","folder":"/repo"}"#.utf8)
        #expect(
            try HubPaths.decoder.decode(Claim.self, from: older).claimedAt
                == Date(timeIntervalSince1970: 1_791_120_672)
        )
    }

    @Test func aReportForAChatsNextMessageShowsAsNotThereYet() throws {
        let folder = try report("20261004-135000", at: Date.now)
        try ChatDelivery.save(
            .init(agent: .codex, chat: "t-1", title: "Fix the chart", kind: .nextMessage),
            in: folder
        )
        let pending = HubWindowModel.destination(of: folder, codexDatabase: nil)
        #expect(pending.agent == "Codex")
        #expect(pending.chat == "Fix the chart (next message)")
        #expect(pending.isWaiting)
        // Once the chat's hook takes it, it's in the chat.
        try HubPaths.encoder.encode(Claim(chat: "codex-t-1", agent: "codex", folder: "", claimedAt: .now + 1))
            .write(to: folder.appending(path: Inbox.claimFile))
        #expect(!HubWindowModel.destination(of: folder, codexDatabase: nil).isWaiting)
    }

    @Test func aClaimWhoseHandOverWasInterruptedLeavesTheReportWaiting() throws {
        let folder = try report("20261004-134000", at: Date.now)
        let ended = Process()
        ended.executableURL = URL(filePath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let stranded = Claim(
            chat: "gone",
            agent: "claude",
            folder: "/repo/wt",
            claimedAt: .now,
            handingOverIn: ended.processIdentifier
        )
        try HubPaths.encoder.encode(stranded).write(to: folder.appending(path: Inbox.claimFile))
        let destination = HubWindowModel.destination(of: folder, codexDatabase: nil)
        #expect(destination.chat == "Waiting in the inbox")
        #expect(destination.isWaiting)
    }

    @Test func aReportListingWithOnlyItsNotesStillShowsThem() throws {
        let folder = paths.root.appending(path: "minimal", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"items":[{"number":1,"title":"Save","note":""}]}"#.write(
            to: folder.appending(path: "report.json"),
            atomically: true,
            encoding: .utf8
        )
        #expect(HubWindowModel.notes(in: folder) == [.init(number: 1, text: "Save: No note")])
        // Without screens, snapshots come from the folder; without an app, routing has no worktree.
        #expect(ReportContent.snapshots(in: folder).isEmpty)
        #expect(Routing.worktree(of: folder, bundleID: "com.example.app") == nil)
    }

    @Test func aWaitSavedAfterAChatTookTheReportDoesntHideIt() throws {
        // A chat whose wait woke when the report was filed took it before the hub decided.
        let taken = try report("20261004-140000", at: .now)
        try HubPaths.encoder.encode(Claim(chat: "claude-s-2", agent: "claude", folder: "/repo/wt", claimedAt: .now))
            .write(to: taken.appending(path: Inbox.claimFile))
        try ChatDelivery.save(
            .init(agent: nil, chat: nil, title: "2 chats work in wt; pick one on the phone", kind: .waiting),
            in: taken
        )
        try ChatDelivery.save(.init(agent: .codex, chat: "t-1", title: "Codex chat", kind: .nextMessage), in: taken)
        #expect(ChatDelivery.load(from: taken) == nil)
        let destination = HubWindowModel.destination(of: taken, codexDatabase: nil)
        #expect(destination.chat == "wt")
        #expect(!destination.isWaiting)

        // A hand-over this process claimed and couldn't finish still says why the report waits.
        let failed = try report("20261004-141000", at: .now)
        let chat = ChatRecord(
            id: "claude-s-3",
            agent: "claude",
            folder: "/repo/wt",
            bundleIDs: ["com.example.app"],
            pid: getpid(),
            registeredAt: .now,
            lastActiveAt: .now
        )
        let inbox = try #require(
            Inbox.reports(for: ["com.example.app"], paths: paths).first {
                $0.folder.lastPathComponent == failed.lastPathComponent
            }
        )
        guard case .claimed = Inbox.claim(inbox, for: chat) else {
            Issue.record("The report wasn't claimed")
            return
        }
        try ChatDelivery.save(
            .init(agent: .claude, chat: "s-3", title: "wt didn't take it", kind: .waiting),
            in: failed
        )
        try Inbox.release(inbox)
        #expect(HubWindowModel.destination(of: failed, codexDatabase: nil).chat == "wt didn't take it")
        #expect(HubWindowModel.destination(of: failed, codexDatabase: nil).isWaiting)
    }

    @Test func aStoppingHubWaitsOnlyForTheReportsItIsHandingOver() throws {
        let first = try report("20261004-150000", at: .now)
        _ = try report("20261004-151000", at: .now)
        let chat = ChatRecord(
            id: "claude-s-4",
            agent: "claude",
            folder: "/repo/wt",
            bundleIDs: ["com.example.app"],
            pid: getpid(),
            registeredAt: .now,
            lastActiveAt: .now
        )
        #expect(Inbox.reportsHandedOver(by: getpid(), paths: paths) == 0)
        let inbox = try #require(
            Inbox.reports(for: ["com.example.app"], paths: paths).first {
                $0.folder.lastPathComponent == first.lastPathComponent
            }
        )
        guard case .claimed = Inbox.claim(inbox, for: chat) else {
            Issue.record("The report wasn't claimed")
            return
        }
        #expect(Inbox.reportsHandedOver(by: getpid(), paths: paths) == 1)
        // Another process's hand-over isn't this one's to wait for.
        #expect(Inbox.reportsHandedOver(by: getpid() + 1, paths: paths) == 0)
        // Stopping waits until the chat has the report.
        let hub = Hub(
            paths: paths,
            devicectl: Devicectl(executable: URL(filePath: "/usr/bin/false")),
            apps: [],
            claudeChats: { [] }
        )
        let handoff = Handoff(hub: hub)
        let started = Date.now
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { try? Inbox.handedOver(inbox) }
        handoff.finish()
        #expect(Date.now.timeIntervalSince(started) >= 0.6)
        #expect(Inbox.reportsHandedOver(by: getpid(), paths: paths) == 0)
        hub.flushWrites()
        withExtendedLifetime(hub) {}
    }

    @Test func thePanelFitsOnShortScreens() {
        #expect(HubPanel.largestContentHeight(screen: 1_400) == 720)
        // On a short screen the header and footer stay on it.
        #expect(HubPanel.largestContentHeight(screen: 640) == 480)
        #expect(HubPanel.largestContentHeight(screen: nil) == 520)
    }

    @Test func theHeaderSaysWhereAppsReachTheHubOnlyWhileItCan() {
        var status = HubStatus(
            pid: 1,
            startedAt: .now,
            apps: [],
            hosts: ["192.168.1.20", "mac.local"],
            port: 8765,
            phones: [],
            simulatorContainers: 0
        )
        #expect(HubWindowModel.reach(status) == "Apps reach it at 192.168.1.20 · port 8765")
        // Tailscale is connected: phones away from the Mac's network reach it too.
        status.remoteHost = "100.101.2.3"
        #expect(HubWindowModel.reach(status) == "Apps reach it at 192.168.1.20 and over Tailscale")
        status.hosts = []
        #expect(HubWindowModel.reach(status) == "Apps reach it over Tailscale")
        // The Mac left its network: the old address is gone.
        status.remoteHost = nil
        #expect(HubWindowModel.reach(status) == "Not on a network, so apps can't reach it")
    }

    @Test func aPhoneAwayFromTheMacThatSendsOverTailscaleIsNotShownAsUnableToSend() {
        func phone(_ state: PhoneState?) -> HubStatus.Phone {
            HubStatus.Phone(name: "P", udid: "U", state: state?.description ?? "", phoneState: state)
        }
        let away = phone(.unreachable(retryInSeconds: 30))
        #expect(HubWindowModel.isAwayOnTailscale(away, lastReportOverTailscale: true))
        // Its last report came over the local network: Xcode's link not reaching it is all there is to say.
        #expect(!HubWindowModel.isAwayOnTailscale(away, lastReportOverTailscale: false))
        // A phone the link reaches is ready, whichever way its last report came.
        #expect(!HubWindowModel.isAwayOnTailscale(phone(.ready(apps: ["a"])), lastReportOverTailscale: true))
        #expect(!HubWindowModel.isAwayOnTailscale(phone(.noWatchedApps), lastReportOverTailscale: true))
        #expect(!HubWindowModel.isAwayOnTailscale(phone(nil), lastReportOverTailscale: true))
    }

    @Test func phonesSayWhyTheyCantTakeReports() {
        func phone(_ state: PhoneState?, text: String = "") -> HubStatus.Phone {
            HubStatus.Phone(name: "P", udid: "U", state: state?.description ?? text, phoneState: state)
        }
        #expect(HubWindowModel.phoneState(phone(.ready(apps: ["com.example.app"]))) == "Ready")
        #expect(HubWindowModel.phoneState(phone(.unreachable(retryInSeconds: 30))) == "Not reachable")
        #expect(HubWindowModel.phoneState(phone(.noWatchedApps)) == "No watched app installed")
        #expect(HubWindowModel.phoneState(phone(.macOffline)) == "Mac offline")
        #expect(
            PhoneState.unreachable(retryInSeconds: 30).description
                == "Not reachable, trying again in 30 s or when a phone wakes"
        )
        // Saved by an earlier hub, as text only.
        #expect(HubWindowModel.phoneState(phone(nil, text: "Ready for com.example.app")) == "Ready")
        #expect(
            HubWindowModel.phoneState(phone(nil, text: "None of the watched apps installed"))
                == "No watched app installed"
        )
    }

    @Test func agentsWhoseChatsGetReportsShowJustThat() {
        let rows = [
            HubWindowModel.claudeRow(.ready),
            HubWindowModel.codexRow(.answered, appName: "ChatGPT", isAppRunning: true),
        ]
        #expect(rows.map(\.name) == ["Claude Code", "Codex"])
        #expect(
            rows.allSatisfy { $0.health == .working && $0.state == "Ready" && $0.advice == nil && $0.command == nil }
        )
    }

    @Test func aFailedCheckSaysWhatHappensToReportsAndWhatToDo() {
        let claude: [(ClaudeCLI.Readiness, state: String, command: String, button: String?)] = [
            (.needs(.install), "Command not found", "curl -fsSL https://claude.ai/install.sh | bash", nil),
            (.doesNotRun, "Command doesn't run", "curl -fsSL https://claude.ai/install.sh | bash", nil),
            (.needs(.update), "Command too old", "claude update", "Update"),
            (.needs(.signIn), "Not signed in", "claude auth login", "Sign in"),
        ]
        for (readiness, state, command, button) in claude {
            let row = HubWindowModel.claudeRow(readiness)
            #expect(row.health == .broken)
            #expect(row.state == state)
            // The hint names the button when there is one.
            #expect(
                row.advice
                    == "Reports for new or closed chats wait in the inbox. "
                    + (button.map { "To fix, click \($0.replacing(" ", with: "\u{00A0}")), or run:" }
                        ?? "To fix, run:")
            )
            #expect(row.command == command)
            // Signing in and updating have a button that runs the command in Terminal; installing
            // runs a download, so it keeps only the command to copy.
            #expect(row.terminalFixTitle == button)
        }
        // Connected but silent, or running with its socket gone, as after an update that moved it.
        for codex in [
            HubWindowModel.codexRow(.notAnswering, appName: "ChatGPT", isAppRunning: true),
            HubWindowModel.codexRow(.notListening, appName: "ChatGPT", isAppRunning: true),
        ] {
            #expect(codex.health == .broken)
            #expect(codex.state == "App not answering")
            #expect(codex.advice == "Reports go in with each chat's next message. Reopen ChatGPT.")
            #expect(codex.command == nil)
        }
    }

    @Test func aCodexAppThatIsntRunningIsntReportedBroken() {
        let notRunning = HubWindowModel.codexRow(.notListening, appName: "Codex", isAppRunning: false)
        #expect(notRunning.health == .limited)
        #expect(notRunning.state == "App not running")
        #expect(notRunning.advice == "Reports go in with each chat's next message until Codex is open.")
        // With only the codex command, there is no app to open.
        let commandOnly = HubWindowModel.codexRow(.notListening, appName: nil, isAppRunning: false)
        #expect(commandOnly.health == .limited)
        #expect(commandOnly.state == "App not installed")
        #expect(commandOnly.advice == "Reports go in with each chat's next message.")
    }

    @Test func aReportTakenBeforeDeliveriesWereSavedNamesItsChat() throws {
        let folder = try report("20261004-100000", at: Date.now)
        let claim = Claim(
            chat: "started-claude-20261004-100000",
            agent: "claude",
            folder: "/repo/.claude/worktrees/report-1",
            claimedAt: .now
        )
        try HubPaths.encoder.encode(claim).write(to: folder.appending(path: Inbox.claimFile))
        let destination = HubWindowModel.destination(of: folder, codexDatabase: nil)
        #expect(destination.agent == "Claude Code")
        #expect(destination.chat == "New chat in report-1")
        // A Codex chat stored no folder: never the folder this process happens to be in.
        #expect(
            HubWindowModel.chatTitle(
                Claim(chat: "codex-unknown", agent: "codex", folder: "", claimedAt: .now),
                codexDatabase: nil
            ) == "Codex chat"
        )
    }

    @Test func theViewerShowsEachSnapshotWithTheNotesItShows() throws {
        let folder = try report("20261004-130000", at: Date.now)
        try Data([0xFF, 0xD8]).write(to: folder.appending(path: "note-2.jpg"))
        let snapshots = HubWindowModel.snapshots(in: folder)
        // Screens' snapshots first, then snapshots attached to notes, as the agent gets them.
        #expect(
            snapshots == [
                .init(file: folder.appending(path: "screen-1.jpg"), title: "Screen", notes: [1]),
                .init(file: folder.appending(path: "note-2.jpg"), title: "History", notes: [2]),
            ]
        )
        #expect(snapshots.map(\.file) == ReportContent.snapshots(in: folder))
        #expect(HubWindowModel.snapshot(showing: 1, in: snapshots) == folder.appending(path: "screen-1.jpg"))
        #expect(HubWindowModel.snapshot(showing: 2, in: snapshots) == folder.appending(path: "note-2.jpg"))
        #expect(HubWindowModel.snapshot(showing: 3, in: snapshots) == nil)
    }

    @Test func theViewerShowsTheOwnSnapshotOfAnOlderElementNote() throws {
        let folder = try report("20261004-130075", at: Date.now)
        // Before notes on one screen shared a picture, an element note kept its own in `picture`.
        let listing: [String: Any] = [
            "screens": [["title": "Today", "images": [["file": "screen-1.jpg", "notes": [1]]]]],
            "items": [
                ["number": 1, "title": "List", "picture": "screen-1.jpg", "attachments": [String]()],
                ["number": 2, "title": "Log milestone", "picture": "note-2.jpg", "attachments": [String]()],
            ],
        ]
        try JSONSerialization.data(withJSONObject: listing).write(to: folder.appending(path: "report.json"))
        try Data([0xFF, 0xD8]).write(to: folder.appending(path: "note-2.jpg"))
        let snapshots = HubWindowModel.snapshots(in: folder)
        #expect(snapshots.map(\.file) == ReportContent.snapshots(in: folder))
        #expect(snapshots.map(\.mainFor) == [[1], [2]])
        #expect(HubWindowModel.snapshot(showing: 2, in: snapshots) == folder.appending(path: "note-2.jpg"))
    }

    @Test func aNoteOnASplitScreenScrollsToThePartThatShowsMostOfIt() throws {
        let folder = try report("20261004-130050", at: Date.now)
        let parts = ["\(UUID().uuidString).jpg", "\(UUID().uuidString).jpg"]
        for file in parts {
            try Data([0xFF, 0xD8]).write(to: folder.appending(path: file))
        }
        func write(snapshotsKey: String, snapshotKey: String) throws {
            let listing: [String: Any] = [
                "screens": [
                    [
                        "title": "Today",
                        snapshotsKey: [
                            ["file": parts[0], "notes": [1], "part": 1, "parts": 2],
                            ["file": parts[1], "notes": [1], "part": 2, "parts": 2],
                        ],
                    ]
                ],
                "items": [["number": 1, "title": "List", snapshotKey: parts[1], "attachments": [String]()]],
            ]
            try JSONSerialization.data(withJSONObject: listing).write(to: folder.appending(path: "report.json"))
        }
        try write(snapshotsKey: "snapshots", snapshotKey: "snapshot")
        let snapshots = HubWindowModel.snapshots(in: folder)
        #expect(snapshots.map(\.mainFor) == [[], [1]])
        #expect(HubWindowModel.snapshot(showing: 1, in: snapshots) == folder.appending(path: parts[1]))

        // Version 1 of report.json named them `images` and `picture`.
        try write(snapshotsKey: "images", snapshotKey: "picture")
        #expect(
            HubWindowModel.snapshot(showing: 1, in: HubWindowModel.snapshots(in: folder))
                == folder.appending(path: parts[1])
        )
    }

    @Test func theViewerShowsOnlySnapshotsInTheReportsOwnFolder() throws {
        let folder = try report("20261004-130100", at: Date.now)
        let secret = paths.inbox.appending(path: "secret.jpg")
        try Data([0xFF, 0xD8]).write(to: secret)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.jpg"), withDestinationURL: secret)
        try FileManager.default.createDirectory(
            at: folder.appending(path: "folder.jpg"),
            withIntermediateDirectories: true
        )
        let escape = "../../secret.jpg"
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: escape).path))
        let listing: [String: Any] = [
            "screens": [["images": [["file": escape, "notes": [1]], ["file": "screen-1.jpg", "notes": [1]]]]],
            "items": [["number": 1, "title": "History", "attachments": ["link.jpg", "folder.jpg", secret.path]]],
        ]
        try JSONSerialization.data(withJSONObject: listing).write(to: folder.appending(path: "report.json"))
        #expect(HubWindowModel.snapshots(in: folder).map(\.file) == [folder.appending(path: "screen-1.jpg")])
    }

    @Test func theViewerOpensTheChatAReportWentTo() throws {
        func claim(_ chat: String, agent: String, folder: String = "", in report: URL) throws {
            try HubPaths.encoder.encode(Claim(chat: chat, agent: agent, folder: folder, claimedAt: .now)).write(
                to: report.appending(path: Inbox.claimFile)
            )
        }
        // What the hub saved when it delivered it, with the folder of the chat that took it.
        let sent = try report("20261004-140000", at: Date.now)
        try claim("claude-s-1", agent: "claude", folder: "/repo", in: sent)
        try ChatDelivery.save(.init(agent: .claude, chat: "s-1", title: "Untitled session", kind: .sent), in: sent)
        let chat = try #require(HubWindowModel.chat(of: sent))
        #expect(chat.agent == .claude && chat.id == "s-1" && chat.folder == "/repo")

        // Taken before deliveries were saved: the chat that took it.
        let taken = try report("20261004-140100", at: Date.now)
        try claim("codex-t-1", agent: "codex", in: taken)
        let codex = try #require(HubWindowModel.chat(of: taken))
        #expect(codex.agent == .codex && codex.id == "t-1" && codex.folder == nil)

        // A chat the hub started: its ID from what the command printed.
        let started = try report("20261004-140200", at: Date.now)
        try claim("started-codex-20261004-140200", agent: "codex", folder: "/repo", in: started)
        try #"{"type":"thread.started","thread_id":"t-2"}"#.write(
            to: started.appending(path: "new-chat-output.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        #expect(HubWindowModel.chat(of: started)?.id == "t-2")
        // It took the report before its worktree existed, and is resumed from the worktree.
        try Inbox.moveClaim(of: started, to: "/repo-worktrees/report-1")
        #expect(HubWindowModel.chat(of: started)?.folder == "/repo-worktrees/report-1")
        #expect(HubWindowModel.chat(of: started)?.id == "t-2")

        // Waiting: nothing to open.
        let waiting = try report("20261004-140300", at: Date.now)
        try ChatDelivery.save(
            .init(agent: .claude, chat: nil, title: "Waiting for claude auth login", kind: .waiting),
            in: waiting
        )
        #expect(HubWindowModel.chat(of: waiting) == nil)
        // A chat took it later: that chat, as the panel shows it.
        try HubPaths.encoder.encode(Claim(chat: "claude-s-2", agent: "claude", folder: "/repo", claimedAt: .now + 5))
            .write(to: waiting.appending(path: Inbox.claimFile))
        let later = try #require(HubWindowModel.chat(of: waiting))
        #expect(later.agent == .claude && later.id == "s-2" && later.folder == "/repo")
        #expect(HubWindowModel.chat(of: try report("20261004-140500", at: Date.now)) == nil)
    }

    @Test func theViewerOpensTheSameChatTheReportRowNames() throws {
        let ended = Process()
        ended.executableURL = URL(filePath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let delivered = Date(timeIntervalSince1970: 1_791_120_000)
        let later = delivered.addingTimeInterval(60)

        // The hub exited after claiming the report but before handing it over: no chat has it.
        let stranded = try report("20261004-141000", at: Date.now)
        try HubPaths.encoder.encode(
            Claim(
                chat: "claude-gone",
                agent: "claude",
                folder: "/repo",
                claimedAt: later,
                handingOverIn: ended.processIdentifier
            )
        )
        .write(to: stranded.appending(path: Inbox.claimFile))
        #expect(HubWindowModel.destination(of: stranded, codexDatabase: nil).isWaiting)
        #expect(HubWindowModel.chat(of: stranded) == nil)

        // The same, after the hub had left it waiting.
        var waiting = ChatDelivery(agent: nil, chat: nil, title: "Waiting for claude auth login", kind: .waiting)
        waiting.deliveredAt = delivered
        try ChatDelivery.save(waiting, in: stranded)
        #expect(HubWindowModel.destination(of: stranded, codexDatabase: nil).isWaiting)
        #expect(HubWindowModel.chat(of: stranded) == nil)

        // Left waiting, then taken by a chat: the row and the viewer both name that chat.
        let taken = try report("20261004-141100", at: Date.now)
        try ChatDelivery.save(waiting, in: taken)
        try HubPaths.encoder.encode(Claim(chat: "codex-t-3", agent: "codex", folder: "/repo", claimedAt: later))
            .write(to: taken.appending(path: Inbox.claimFile))
        #expect(!HubWindowModel.destination(of: taken, codexDatabase: nil).isWaiting)
        let chat = try #require(HubWindowModel.chat(of: taken))
        #expect(chat.agent == .codex && chat.id == "t-3" && chat.folder == "/repo")
        // In the same millisecond, or dated a moment before the wait it came after, the claim still wins.
        for offset in [0.0002, -0.01] {
            try HubPaths.encoder.encode(
                Claim(
                    chat: "codex-t-3",
                    agent: "codex",
                    folder: "/repo",
                    claimedAt: delivered.addingTimeInterval(offset)
                )
            )
            .write(to: taken.appending(path: Inbox.claimFile))
            #expect(!HubWindowModel.destination(of: taken, codexDatabase: nil).isWaiting)
            #expect(HubWindowModel.chat(of: taken)?.id == "t-3")
        }
    }
}
#endif
