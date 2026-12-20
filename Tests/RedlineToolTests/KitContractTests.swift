#if os(macOS) && REDLINE
import Foundation
import Testing
@testable import Redline
@testable import RedlineTool

/// The kit and the Mac each declare the messages between them and the report files, in their own
/// modules.
///
/// These tests write with one side and read with the other, so the two can't drift.
struct KitContractTests {
    private let date = Date(timeIntervalSince1970: 1_791_000_000)

    /// Encodes with the kit, decodes as the Mac's type, and back.
    private func kitToMac<Kit: Encodable, Mac: Codable>(_ value: Kit, as type: Mac.Type) throws -> Mac {
        let line = try HubLink.encode(value)
        let mac = try HubMessage.decode(type, from: line.dropLast())
        // The Mac writes the same bytes back.
        #expect(HubMessage.encode(mac) == line)
        return mac
    }

    @Test func everyMessageReadsTheSameOnBothSides() throws {
        let address = HubLink.Address(
            device: "D",
            hosts: ["192.168.1.2", "mac.local"],
            port: 47361,
            token: "t",
            uploads: false
        )
        #expect(
            try kitToMac(address, as: HubMessage.Address.self)
                == HubMessage.Address(
                    device: "D",
                    hosts: ["192.168.1.2", "mac.local"],
                    port: 47361,
                    token: "t",
                    uploads: false
                )
        )
        // The other way: what the hub leaves on the phone, the kit reads.
        let left = HubMessage.Address(device: "D", hosts: ["h"], remoteHost: "100.101.2.3", port: 1, token: "t")
        #expect(
            try HubLink.decode(HubLink.Address.self, from: HubMessage.encode(left).dropLast())
                == HubLink.Address(device: "D", hosts: ["h"], remoteHost: "100.101.2.3", port: 1, token: "t")
        )

        let hello = HubLink.Hello(device: "D", bundleID: "com.example.app", nonce: "a")
        #expect(
            try kitToMac(hello, as: HubMessage.Hello.self)
                == HubMessage.Hello(
                    kind: "hello",
                    device: "D",
                    bundleID: "com.example.app",
                    nonce: "a",
                    version: HubLink.kitVersion
                )
        )
        // The kit and the Mac tool are released together, at one version.
        #expect(HubLink.kitVersion == Update.version)
        let challenge = HubMessage.Challenge(nonce: "h", proof: "p")
        #expect(
            try HubLink.decode(HubLink.Challenge.self, from: HubMessage.encode(challenge).dropLast())
                == HubLink.Challenge(nonce: "h", proof: "p")
        )
        let turnedDown = HubMessage.Challenge(nonce: "h", refused: "why")
        #expect(
            try HubLink.decode(HubLink.Challenge.self, from: HubMessage.encode(turnedDown).dropLast())
                == HubLink.Challenge(nonce: "h", refused: "why")
        )

        let offer = HubLink.Offer(
            device: "D",
            bundleID: "com.example.app",
            proof: "p",
            reports: [.init(id: "20261003-215826", finishedAt: date)]
        )
        let macOffer = try kitToMac(offer, as: HubMessage.Offer.self)
        #expect(macOffer.reports.map(\.id) == ["20261003-215826"])
        #expect(macOffer.reports.first?.finishedAt == date)

        let answer = HubMessage.Answer(want: ["a"], delivered: ["b"], refused: "why")
        #expect(
            try HubLink.decode(HubLink.Answer.self, from: HubMessage.encode(answer).dropLast())
                == HubLink.Answer(wanted: ["a"], delivered: ["b"], refused: "why")
        )

        let upload = HubLink.Upload(
            id: "r",
            files: ["report.json": Data("{}".utf8), "screen-1.jpg": Data([0xFF, 0xD8])]
        )
        #expect(try kitToMac(upload, as: HubMessage.Upload.self) == HubMessage.Upload(id: "r", files: upload.files))

        let reply = HubMessage.Reply(delivered: ["r"])
        #expect(
            try HubLink.decode(HubLink.Reply.self, from: HubMessage.encode(reply).dropLast())
                == HubLink.Reply(delivered: ["r"])
        )

        let request = HubLink.ChatsRequest(
            device: "D",
            bundleID: "com.example.app",
            proof: "p",
            sourceFile: "/w/App.swift",
            firstReportChatID: "preview"
        )
        #expect(
            try kitToMac(request, as: HubMessage.ChatsRequest.self)
                == HubMessage.ChatsRequest(
                    kind: "chats",
                    device: "D",
                    bundleID: "com.example.app",
                    proof: "p",
                    sourceFile: "/w/App.swift",
                    firstReportChatID: "preview"
                )
        )
        // An offer is never taken for a question about chats: it has no kind.
        #expect(throws: DecodingError.self) {
            try HubMessage.decode(HubMessage.ChatsRequest.self, from: try HubLink.encode(offer).dropLast())
        }

        let check = HubLink.CheckRequest(device: "D", bundleID: "com.example.app", proof: "p", id: "c1", reached: true)
        #expect(
            try kitToMac(check, as: HubMessage.CheckRequest.self)
                == HubMessage.CheckRequest(
                    kind: "check",
                    device: "D",
                    bundleID: "com.example.app",
                    proof: "p",
                    id: "c1",
                    reached: true
                )
        )
        // A check isn't taken for an offer, nor for a question about chats.
        #expect(throws: DecodingError.self) {
            try HubMessage.decode(HubMessage.Offer.self, from: try HubLink.encode(check).dropLast())
        }
        let asChats = try? HubMessage.decode(HubMessage.ChatsRequest.self, from: try HubLink.encode(check).dropLast())
        #expect(asChats?.kind != "chats")
        #expect(
            try HubLink.decode(HubLink.CheckReply.self, from: HubMessage.encode(HubMessage.CheckReply()).dropLast())
                == HubLink.CheckReply()
        )
        #expect(
            try HubLink.decode(
                HubLink.CheckReply.self,
                from: HubMessage.encode(HubMessage.CheckReply(refused: "why")).dropLast()
            ) == HubLink.CheckReply(refused: "why")
        )
        // The hub opens the app with the check's ID in the variable the kit reads.
        #expect(HubLink.checkVariable == TailscaleCheck.variable)

        let list = HubMessage.ChatList(
            agents: ["claude", "codex"],
            chats: [
                HubMessage.Chat(
                    id: "s1",
                    agent: "claude",
                    title: "Let",
                    folder: "wt",
                    isSameWorktree: true,
                    lastActive: date
                )
            ],
            worktree: "wt",
            newChatBase: "main"
        )
        let kitList = try HubLink.decode(HubLink.ChatList.self, from: HubMessage.encode(list).dropLast())
        #expect(kitList.agents == ["claude", "codex"])
        #expect(
            kitList.chats == [
                HubLink.Chat(
                    id: "s1",
                    agent: "claude",
                    title: "Let",
                    folder: "wt",
                    isSameWorktree: true,
                    lastActive: date
                )
            ]
        )
        #expect(kitList.worktree == "wt" && kitList.newChatBase == "main" && kitList.refused == nil)
    }

    /// The kit's chat list before it had the build's branch and commit, as apps built with that
    /// version read the hub's answer.
    private struct ChatListBeforeBuildBranch: Codable, Equatable {
        var agents: [String]
        var chats: [HubLink.Chat]
        var worktree: String?
        var newChatBase: String?
        var newChats: [String]?
        var refused: String?
    }

    @Test func theBuildsBranchOrCommitReachesTheKitAndOlderSidesDoWithoutThem() throws {
        let onMain = HubMessage.ChatList(
            agents: ["claude"],
            chats: [],
            worktree: "wt",
            newChatBase: "main",
            newChats: ["claude"]
        )
        var onFeature = onMain
        onFeature.buildBranch = "feature/growth-card"
        var onNoBranch = onMain
        onNoBranch.buildCommit = "1a2b3c4"
        for list in [onFeature, onNoBranch] {
            let line = HubMessage.encode(list)
            let kitList = try HubLink.decode(HubLink.ChatList.self, from: line.dropLast())
            #expect(kitList.buildBranch == list.buildBranch && kitList.buildCommit == list.buildCommit)
            #expect(try HubLink.encode(kitList) == line)
            // A kit from before reads the rest of the answer as it did.
            #expect(
                try HubLink.decode(ChatListBeforeBuildBranch.self, from: line.dropLast())
                    == ChatListBeforeBuildBranch(
                        agents: ["claude"],
                        chats: [],
                        worktree: "wt",
                        newChatBase: "main",
                        newChats: ["claude"]
                    )
            )
        }

        // A hub from before leaves both out, as this one does when the build's worktree is on main:
        // the phone shows no line.
        let earlier = #"{"agents":["claude"],"chats":[],"newChatBase":"main","newChats":["claude"],"worktree":"wt"}"#
        #expect(HubMessage.encode(onMain) == Data((earlier + "\n").utf8))
        let fromEarlier = try HubLink.decode(HubLink.ChatList.self, from: Data(earlier.utf8))
        #expect(fromEarlier.buildBranch == nil && fromEarlier.buildCommit == nil)
        #expect(fromEarlier.startsNewChats("claude"))
    }

    @Test func bothSidesMakeTheSameProofs() {
        let nonces = HubMessage.Nonces(app: HubLink.nonce(), hub: HubMessage.nonce())
        let hubProof = HubMessage.proof(.hub, token: "t", nonces: nonces)
        let appProof = HubMessage.proof(.app, token: "t", nonces: nonces)
        #expect(HubLink.proof(.hub, token: "t", appNonce: nonces.app, hubNonce: nonces.hub) == hubProof)
        #expect(HubLink.proof(.app, token: "t", appNonce: nonces.app, hubNonce: nonces.hub) == appProof)
        // The kit takes the hub's proof and answers with the one the hub checks.
        let hello = HubLink.Hello(device: "D", bundleID: "com.example.app", nonce: nonces.app)
        let challenge = HubLink.Challenge(nonce: nonces.hub, proof: hubProof)
        #expect(HubLink.appProof(after: challenge, to: hello, token: "t") == appProof)
    }

    @Test func theKitKeepsOnlyPicksOfAgentsTheMacSendsTo() {
        #expect(Report.Destination.supportedAgents == Set(Agent.allCases.map(\.rawValue)))
        for agent in Agent.allCases {
            #expect(Report.Destination(agent: agent.rawValue, chat: "c-1", title: "Fix it").isForSupportedAgent)
        }
        // A pick saved by an earlier version for an agent no longer supported is forgotten.
        #expect(!Report.Destination(agent: "cursor", chat: "c-1", title: "Fix it").isForSupportedAgent)
    }

    @Test func theKitsFoldersAreWhereTheMacLooks() {
        let store = ReportStore(root: URL(filePath: "/container/Library/Application Support/Redline"))
        #expect(store.hubAddressFile.path == "/container/" + HubMessage.addressPath)
        #expect(store.reportsDirectory.path == "/container/" + ReportFolder.path)
    }

    @Test func theKitTakesTheMacsMarkAsDelivered() throws {
        let store = ReportStore(
            root: FileManager.default.temporaryDirectory.appending(path: "KitContractTests-\(UUID().uuidString)")
        )
        defer { try? FileManager.default.removeItem(at: store.root) }
        try store.saveDraft([])
        let started = try store.beginReport(date: date)
        let report = Report(
            id: started.id,
            createdAt: date,
            app: Report.App(),
            device: Report.Device(model: "iPhone18,1", systemName: "iOS", systemVersion: "27.0"),
            screens: [],
            items: []
        )
        try store.finishReport(report, in: started.folder)
        #expect(store.undeliveredReports().map(\.id) == [started.id])
        // A simulator's hub marks a report it has copied.
        try Data().write(to: started.folder.appending(path: ReportFolder.deliveredMark))
        #expect(store.undeliveredReports().isEmpty)
    }

    @Test func theMacReadsEveryFieldItUsesFromTheKitsReport() throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "KitContractTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "inbox/com.example.app/20261004-120950-00000001", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["screen-1.jpg", "note-2.jpg"] { try Data([0xFF, 0xD8]).write(to: folder.appending(path: file)) }
        let element = ElementSnapshot(
            role: "Button",
            label: "Save",
            value: nil,
            identifier: "editor.save",
            className: nil,
            isContainer: false,
            frame: .zero
        )
        // A group with no name of its own, known by what it holds.
        var form = ElementSnapshot(
            role: "Group",
            label: nil,
            value: nil,
            identifier: nil,
            className: nil,
            isContainer: true,
            frame: .zero
        )
        form.contents = ["Title", "Save"]
        form.contentCount = 2
        let report = Report(
            id: "20261004-120950",
            createdAt: date,
            app: .init(
                bundleID: "com.example.app",
                name: "Example",
                version: "1.0",
                build: "1",
                sourceFile: "/w/App/AppMain.swift"
            ),
            device: .init(model: "iPhone", systemName: "iOS", systemVersion: "26.0"),
            screens: [
                .init(
                    id: "s1",
                    title: "Editor",
                    viewController: nil,
                    notes: [1, 3],
                    snapshots: [
                        .init(
                            file: "screen-1.jpg",
                            part: 1,
                            parts: 1,
                            stitchedFrom: 1,
                            isEarlierState: false,
                            notes: [1, 3],
                            width: 10,
                            height: 20
                        )
                    ]
                )
            ],
            items: [
                .init(
                    number: 1,
                    kind: .element,
                    note: "Too small",
                    createdAt: date,
                    title: "Save",
                    element: element,
                    ancestors: [form],
                    screen: "s1",
                    screenTitle: "Editor",
                    snapshot: "screen-1.jpg",
                    outline: nil,
                    attachments: []
                ),
                .init(
                    number: 2,
                    kind: .photo,
                    note: "",
                    createdAt: date,
                    title: "Photo",
                    element: nil,
                    ancestors: [],
                    screen: nil,
                    screenTitle: nil,
                    snapshot: nil,
                    outline: nil,
                    attachments: ["note-2.jpg"]
                ),
                .init(
                    number: 3,
                    kind: .drawing,
                    note: "Cramped",
                    createdAt: date,
                    title: "Drawing around Save",
                    element: nil,
                    ancestors: [form],
                    screen: "s1",
                    screenTitle: "Editor",
                    snapshot: "screen-1.jpg",
                    outline: .init(x: 1, y: 2, width: 3, height: 4),
                    attachments: [],
                    encloses: [element],
                    enclosedCount: 13
                ),
            ],
            destination: .init(agent: "codex", chat: "t-1", title: "Fix it", newChat: nil)
        )
        try ReportStore(root: root).finishReport(report, in: folder)

        let listing = try #require(ReportListing.load(from: folder))
        #expect(listing.app?.name == "Example")
        #expect(listing.app?.sourceFile == "/w/App/AppMain.swift")
        #expect(listing.destination?.agent == "codex" && listing.destination?.chat == "t-1")
        #expect(listing.screens?.first?.title == "Editor")
        #expect(listing.screens?.first?.snapshots.first?.notes == [1, 3])
        #expect(listing.items?.first?.element?.identifier == "editor.save")
        #expect(listing.items?.first?.ancestors?.first?.contents == ["Title", "Save"])
        #expect(listing.items?.first?.ancestors?.first?.description == #"Group "Title" and "Save""#)
        #expect(listing.items?.last?.encloses?.first?.identifier == "editor.save")
        #expect(listing.items?.last?.enclosedCount == 13)
        #expect(listing.items?[1].attachments == ["note-2.jpg"])

        // Every reader gets the whole report, not its fallback.
        #expect(ReportContent.snapshots(in: folder).map(\.lastPathComponent) == ["screen-1.jpg", "note-2.jpg"])
        #expect(HubWindowModel.snapshots(in: folder).map(\.title) == ["Editor", "Photo"])
        #expect(
            HubWindowModel.notes(in: folder).map(\.text) == [
                "Save: Too small", "Photo: No note", "Drawing around Save: Cramped",
            ]
        )
        #expect(
            Routing.destination(of: folder, bundleID: "com.example.app") { _, _ in
                HubMessage.ChatList(agents: [], chats: [])
            } == .chat(.codex, id: "t-1")
        )
        let source = ReportSource(
            kind: .phone,
            device: "D",
            deviceName: "Test iPhone",
            bundleID: "com.example.app",
            reportID: report.id,
            receivedAt: date
        )
        let text = ReportContent.text(for: InboxReport(folder: folder, source: source, claim: nil))
        #expect(text.hasPrefix("UI report from Test iPhone · Example"))
        #expect(text.contains(#"1. Save (Button, editor.save), in Group "Title" and "Save": Too small"#))
        #expect(
            text.contains(
                #"3. Drawing around Save, enclosing Button "Save" (editor.save) and 12 more, in Group "Title" and "Save": Cramped"#
            )
        )
    }

    @Test func everyReaderUsesTheSnapshotNamesTheReportGives() throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "KitContractTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "inbox/com.example.app/20261004-162330-00000001", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // As the kit names them: two parts of a stitched screen, its earlier state, two photos.
        let files = (0..<5).map { _ in Report.makeSnapshotFileName() }
        for file in files { try Data([0xFF, 0xD8]).write(to: folder.appending(path: file)) }
        func snapshot(_ index: Int, part: Int, parts: Int, earlier: Bool, notes: [Int]) -> Report.Snapshot {
            Report.Snapshot(
                file: files[index],
                part: part,
                parts: parts,
                stitchedFrom: parts,
                isEarlierState: earlier,
                notes: notes,
                width: 10,
                height: 20
            )
        }
        func item(_ number: Int, file: String?, attachments: [String] = []) -> Report.Item {
            Report.Item(
                number: number,
                kind: file == nil ? .photo : .element,
                note: "Note \(number)",
                createdAt: date,
                title: "Item \(number)",
                element: nil,
                ancestors: [],
                screen: file == nil ? nil : "screen-1",
                screenTitle: file == nil ? nil : "Patterns",
                snapshot: file,
                outline: nil,
                attachments: attachments
            )
        }
        let report = Report(
            id: "20261004-162330",
            createdAt: date,
            app: .init(bundleID: "com.example.app", name: "Example", version: "1.0", build: "1"),
            device: .init(model: "iPhone", systemName: "iOS", systemVersion: "26.0"),
            screens: [
                .init(
                    id: "screen-1",
                    title: "Patterns",
                    viewController: nil,
                    notes: [1, 2, 3],
                    snapshots: [
                        snapshot(2, part: 1, parts: 1, earlier: true, notes: [3]),
                        snapshot(0, part: 1, parts: 2, earlier: false, notes: [1]),
                        snapshot(1, part: 2, parts: 2, earlier: false, notes: [2]),
                    ]
                )
            ],
            items: [
                item(1, file: files[0]),
                item(2, file: files[1]),
                item(3, file: files[2]),
                item(4, file: nil, attachments: [files[3], files[4]]),
            ]
        )
        try ReportStore(root: root).finishReport(report, in: folder)

        let source = ReportSource(
            kind: .phone,
            device: "D",
            deviceName: "Test iPhone",
            bundleID: "com.example.app",
            reportID: report.id,
            receivedAt: date
        )
        let message = ReportContent.text(for: InboxReport(folder: folder, source: source, claim: nil))
        let summary = try String(contentsOf: folder.appending(path: "report.md"), encoding: .utf8)
        let json = try String(contentsOf: folder.appending(path: "report.json"), encoding: .utf8)
        for text in [message, summary, json] {
            let named = Set(text.matches(of: /[A-Za-z0-9-]+\.jpg/).map { String($0.output) })
            #expect(named == Set(files))
        }
        let order = [files[2], files[0], files[1], files[3], files[4]]
        #expect(ReportContent.snapshots(in: folder).map(\.lastPathComponent) == order)
        #expect(HubWindowModel.snapshots(in: folder).map(\.file.lastPathComponent) == order)

        // The names say nothing, so the agent and the viewer are told which snapshot is an earlier
        // state and which is a part.
        func path(_ index: Int) -> String { folder.appending(path: files[index]).path }
        #expect(message.contains(path(2) + "\nPatterns, earlier state, before the screen changed\n3. Item 3: Note 3"))
        #expect(message.contains(path(0) + "\nPatterns, part 1 of 2\n1. Item 1: Note 1"))
        #expect(message.contains(path(1) + "\nPatterns, part 2 of 2\n2. Item 2: Note 2"))
        #expect(message.contains(path(3) + "\n" + path(4) + "\n4. Item 4: Note 4"))
        #expect(
            HubWindowModel.snapshots(in: folder).map(\.title) == [
                "Patterns, earlier state, before the screen changed", "Patterns, part 1 of 2", "Patterns, part 2 of 2",
                "Item 4", "Item 4",
            ]
        )

        // Only version 2's keys are written.
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["version"] as? Int == 2)
        let screen = try #require((object["screens"] as? [[String: Any]])?.first)
        #expect(screen["snapshots"] != nil && screen["images"] == nil)
        let item = try #require((object["items"] as? [[String: Any]])?.first)
        #expect(item["snapshot"] as? String == files[0] && item["picture"] == nil)
    }

    /// A report written before images were called snapshots, as the phone keeps it among its sent
    /// reports and as the Mac keeps it in its inbox.
    @Test func aVersionOneReportReadsOnBothSides() throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "KitContractTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = ReportStore(root: root.appending(path: "phone", directoryHint: .isDirectory))
        let sent = phone.reportsDirectory.appending(path: VersionOneReport.id, directoryHint: .isDirectory)
        let inbox = root.appending(path: "inbox/com.example.app/20261004-162330-00000001", directoryHint: .isDirectory)
        for folder in [sent, inbox] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(VersionOneReport.json.utf8).write(to: folder.appending(path: "report.json"))
            try Data(VersionOneReport.markdown.utf8).write(to: folder.appending(path: "report.md"))
            for file in VersionOneReport.files { try Data([0xFF, 0xD8]).write(to: folder.appending(path: file)) }
        }

        // The phone: the list of sent reports and the report as sent.
        let report = try #require(phone.sentReports().first?.report)
        #expect(report.version == nil)
        #expect(
            report.screens.map { $0.snapshots.map(\.file) } == [
                ["screen-1-earlier-1.jpg", "screen-1.jpg"], ["screen-2.jpg"],
            ]
        )
        #expect(report.screens.first?.snapshots.first?.isEarlierState == true)
        #expect(
            report.items.map(\.snapshot) == [
                "screen-1-earlier-1.jpg", "screen-1.jpg", "screen-1.jpg", "screen-2.jpg", nil,
            ]
        )
        #expect(report.items.last?.attachments == ["note-5.jpg"])
        #expect(report.contents == "5 notes, 2 screens")

        // The Mac: the panel, the report viewer and the message to the agent.
        let listing = try #require(ReportListing.load(from: inbox))
        #expect(
            listing.screens?.map { $0.snapshots.map(\.file) } == [
                ["screen-1-earlier-1.jpg", "screen-1.jpg"], ["screen-2.jpg"],
            ]
        )
        #expect(ReportContent.snapshots(in: inbox).map(\.lastPathComponent) == VersionOneReport.files)
        #expect(
            HubWindowModel.snapshots(in: inbox).map(\.title) == [
                "Patterns, earlier state, before the screen changed", "Patterns", "History", "Today",
            ]
        )
        #expect(
            HubWindowModel.snapshot(showing: 1, in: HubWindowModel.snapshots(in: inbox))?.lastPathComponent
                == "screen-1-earlier-1.jpg"
        )
        #expect(HubWindowModel.notes(in: inbox).count == 5)
        let source = ReportSource(
            kind: .phone,
            device: "D",
            deviceName: "Test iPhone",
            bundleID: "com.example.app",
            reportID: VersionOneReport.id,
            receivedAt: date
        )
        let inboxReport = InboxReport(folder: inbox, source: source, claim: nil)
        let text = ReportContent.text(for: inboxReport)
        #expect(text.hasPrefix("UI report from Test iPhone · Sample App"))
        #expect(
            text.contains(
                inbox.appending(path: "screen-1-earlier-1.jpg").path
                    + "\nPatterns, earlier state, before the screen changed\n1. Weight in kg by age"
            )
        )
        #expect(text.contains(inbox.appending(path: "note-5.jpg").path + "\n5. Today: Same bug in another app"))
        let attached = ReportContent.items(for: inboxReport, budget: 1_000_000).items.compactMap { item -> String? in
            if case .image(let file, _) = item { file.lastPathComponent } else { nil }
        }
        #expect(attached == VersionOneReport.files)
    }
}
#endif
