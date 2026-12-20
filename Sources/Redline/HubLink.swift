#if REDLINE
import CryptoKit
import Darwin
import Foundation
import Network

/// Sends this app's reports to the Mac's hub over the local network, or over Tailscale when the Mac
/// and the phone both have it.
///
/// The hub leaves its address and a token in the app's folder over Xcode's device link, once; the
/// token shows the hub that the reports come from a phone paired with that Mac. iOS can ask once
/// per app for local network access when a local address is used.
///
/// One connection, one line of JSON per message:
/// 1. The app says who it is (`Hello`), and the hub proves it holds the app's token
///    (`Challenge`). The token itself never crosses the network, so whatever answers at an old
///    address learns nothing it could use, and is sent nothing until it proves it's the hub.
/// 2. The app offers the reports the Mac hasn't confirmed (`Offer`), with its own proof.
/// 3. The hub answers which it wants and which it already has (`Answer`).
/// 4. The app sends each wanted report's files (`Upload`).
/// 5. The hub confirms what it now has (`Reply`).
enum HubLink {
    /// The kit's version, sent in `Hello`.
    ///
    /// A hub older than this updates itself.
    ///
    /// The same as `version` in Sources/RedlineTool/main.swift and in package.json.
    static let kitVersion = "0.3.0"

    /// What the hub leaves in the app's folder.
    struct Address: Codable, Equatable, Sendable {
        /// This phone's UDID, which an app can't find out on its own.
        var device: String
        var hosts: [String]
        /// The Mac's Tailscale address, left by a hub on a Mac with Tailscale connected.
        ///
        /// Missing from addresses left by an older hub.
        var remoteHost: String? = nil
        var port: UInt16
        /// Shared by the hub and this app: only a Mac paired with the phone can leave it here.
        ///
        /// Never sent over the network; each side proves it holds it. Missing from addresses left
        /// by an older hub, which the hub turns down until it leaves a new one.
        var token: String?
        /// False in a simulator, where the hub takes reports from the app's folder: the app only
        /// asks which chats a report can go to.
        var uploads: Bool? = nil
        /// Set only while the Mac has a test ready for this app.
        var firstReportChatID: String? = nil

        /// Whether the app sends the hub its reports' files.
        ///
        /// Older hubs leave `uploads` out; they always took uploads.
        var acceptsUploads: Bool { uploads ?? true }

        /// `remoteHost`, when it is an address Tailscale gives a device.
        ///
        /// Those are in 100.64.0.0/10 or fd7a:115c:a1e0::/48. Anything else in the file is left
        /// unused.
        var tailscaleHost: String? {
            guard let remoteHost, Self.isTailscale(remoteHost) else { return nil }
            return remoteHost
        }

        /// Every address the hub may answer at: its Tailscale address, then its local ones.
        ///
        /// The app tries them all at the same time.
        var endpoints: [String] {
            guard let tailscaleHost else { return hosts }
            return [tailscaleHost] + hosts.filter { $0 != tailscaleHost }
        }

        private static func isTailscale(_ host: String) -> Bool {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            let octets = parts.compactMap { UInt8($0) }
            if parts.count == 4, octets.count == 4 {
                return octets[0] == 100 && (64...127).contains(octets[1])
            }
            var ipv6 = in6_addr()
            guard inet_pton(AF_INET6, host, &ipv6) == 1 else { return false }
            return withUnsafeBytes(of: ipv6) { Array($0) }.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
        }
    }

    /// Step 1: the app's first line on every connection: which phone and app, so the hub knows
    /// whose token to prove it holds, and a fresh random value for that proof.
    struct Hello: Codable, Equatable, Sendable {
        /// Always "hello".
        var kind = "hello"
        var device: String
        var bundleID: String
        var nonce: String
        /// The kit's version.
        ///
        /// A hub that reads it and is older updates itself; older hubs ignore it.
        var version: String? = HubLink.kitVersion
    }

    /// Step 1: the hub's reply to `Hello`: proof that it holds the app's token, and a fresh random
    /// value of its own for the app's proof.
    struct Challenge: Codable, Equatable, Sendable {
        var nonce: String
        /// Nil when the hub turned the app down.
        var proof: String? = nil
        /// Why the hub turned the app down, when it did.
        var refused: String? = nil
    }

    /// A report the Mac hasn't confirmed, named by its folder.
    struct OfferedReport: Codable, Equatable, Sendable {
        var id: String
        var finishedAt: Date
    }

    /// Step 2: the reports the phone offers the hub, oldest first.
    struct Offer: Codable, Equatable, Sendable {
        var device: String
        var bundleID: String
        /// Proves the offer comes from the phone and app the token was given to.
        var proof: String
        var reports: [OfferedReport]
    }

    /// Step 3: which offered reports the hub wants, and which it already has.
    struct Answer: Codable, Equatable, Sendable {
        /// Reports to send now.
        var wanted: [String]
        /// Reports the Mac already has, or doesn't take: the app can stop offering them.
        var delivered: [String]
        /// Why the hub turned the offer down, when it did.
        var refused: String?

        private enum CodingKeys: String, CodingKey {
            case wanted = "want"
            case delivered, refused
        }
    }

    /// Step 4: one wanted report's files.
    struct Upload: Codable, Equatable, Sendable {
        var id: String
        /// File name to contents.
        ///
        /// Encoded as base64 in the line.
        var files: [String: Data]
    }

    /// Step 5: the reports the hub now has.
    struct Reply: Codable, Equatable, Sendable {
        var delivered: [String]
    }

    /// Before the user sends, the app asks which chats a report can go to, in place of an offer.
    struct ChatsRequest: Codable, Equatable, Sendable {
        /// Always "chats": tells this request from an offer.
        var kind = "chats"
        var device: String
        var bundleID: String
        var proof: String
        var sourceFile: String?
        /// Present only when the user opens or confirms the first report preview.
        var firstReportChatID: String? = nil
    }

    /// Sent when the hub opened the app to check Tailscale, in place of an offer.
    struct CheckRequest: Codable, Equatable, Sendable {
        /// Always "check": tells this request from an offer.
        var kind = "check"
        var device: String
        var bundleID: String
        var proof: String
        /// The check the hub asked for when it opened the app.
        var id: String
        /// Whether the app reached the Mac's Tailscale address; false when it says so over a local
        /// address.
        var reached: Bool
    }

    /// The hub's answer to a check.
    struct CheckReply: Codable, Equatable, Sendable {
        var refused: String? = nil
    }

    /// The variable the hub sets in the app's environment when it opens the app to check
    /// Tailscale, holding the check's ID.
    ///
    /// Must match the Mac's `TailscaleCheck.variable`.
    static let checkVariable = "REDLINE_CHECK_TAILSCALE"

    /// How a Tailscale check went, as the app tells the person holding the phone.
    enum CheckOutcome: Equatable, Sendable {
        /// The app reached the Mac over Tailscale, and the hub has the result.
        case reached
        /// The Mac's Tailscale address didn't answer; the hub heard so over a local address.
        case unreachable
        /// The hub couldn't be told either way.
        case notSent
    }

    /// Checks that the app reaches the Mac over Tailscale, as the hub asked when it opened the app.
    ///
    /// Tries only the Mac's Tailscale address first, which only Tailscale carries, so a local
    /// network can't make the check pass. When it doesn't answer, the app says so to the hub over a
    /// local address.
    @concurrent
    static func checkTailscale(id: String, bundleID: String, address: Address, patience: TimeInterval) async
        -> CheckOutcome
    {
        guard let token = address.token, let port = NWEndpoint.Port(rawValue: address.port) else { return .notSent }
        if let host = address.tailscaleHost {
            let line = Line(host: host, port: port)
            defer { line.close() }
            if await line.open(patience: min(patience, 8)),
                case .proven(let proof) = await greet(line, device: address.device, bundleID: bundleID, token: token),
                await sendCheck(id: id, reached: true, on: line, proof: proof, address: address, bundleID: bundleID)
            {
                return .reached
            }
        }
        var local = address
        local.remoteHost = nil
        let reached = await reach(local, bundleID: bundleID, token: token, port: port, patience: patience)
        guard let (line, proof) = reached.hub else { return .notSent }
        defer { line.close() }
        let sent = await sendCheck(id: id, reached: false, on: line, proof: proof, address: address, bundleID: bundleID)
        return sent ? .unreachable : .notSent
    }

    /// Sends the check's result on a line whose hub has proven itself, and reads the hub's answer.
    ///
    /// True when the hub took it.
    private static func sendCheck(
        id: String,
        reached: Bool,
        on line: Line,
        proof: String,
        address: Address,
        bundleID: String
    ) async -> Bool {
        let request: Data
        do {
            request = try encode(
                CheckRequest(device: address.device, bundleID: bundleID, proof: proof, id: id, reached: reached)
            )
        } catch {
            Log.hubLink.error("Couldn't write the Tailscale check: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard await line.send(request), let data = await line.read() else { return false }
        do {
            let reply = try decode(CheckReply.self, from: data)
            if let refused = reply.refused {
                Log.hubLink.notice("The hub turned down the Tailscale check: \(refused, privacy: .public)")
                return false
            }
            return true
        } catch {
            Log.hubLink.error(
                "Couldn't read the hub's answer to the check: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    /// An open chat a report can go to.
    struct Chat: Codable, Equatable, Sendable, Identifiable {
        var id: String
        /// `claude` or `codex`.
        var agent: String
        var title: String
        /// The last part of the chat's folder.
        var folder: String
        /// The chat works in the worktree the app was built from.
        var isSameWorktree: Bool
        var lastActive: Date

        private enum CodingKeys: String, CodingKey {
            case id, agent, title, folder, lastActive
            case isSameWorktree = "sameWorktree"
        }
    }

    /// The hub's answer to a chats request.
    struct ChatList: Codable, Equatable, Sendable {
        /// The agents on the Mac reports can go to, in the order to show them.
        var agents: [String]
        var chats: [Chat]
        /// The last part of the worktree the app was built from.
        var worktree: String?
        /// The branch a new chat's worktree starts from, such as "main".
        var newChatBase: String? = nil
        /// The agents that can start a new chat; nil, from an older Mac, for every agent.
        var newChats: [String]? = nil
        /// The branch the build's worktree is on when the phone asks, such as "feature/growth-card".
        ///
        /// Nil when that is `newChatBase`, the worktree is on no branch, the Mac can't tell the
        /// worktree or start new chats, or the Mac is older.
        var buildBranch: String? = nil
        /// The first seven characters of the commit the build's worktree is on when it is on no
        /// branch, such as "1a2b3c4".
        ///
        /// Nil when the worktree is on a branch, the Mac can't tell the worktree or start new chats,
        /// or the Mac is older.
        var buildCommit: String? = nil
        var firstReportChatID: String? = nil
        var refused: String?

        /// Both the address and the current answer for this build must name one eligible chat.
        func firstReportDestination(for address: Address) -> Report.Destination? {
            guard let id = address.firstReportChatID, !id.isEmpty, firstReportChatID == id,
                refused == nil
            else { return nil }
            let matches = chats.filter { $0.id == id }
            guard matches.count == 1, let chat = matches.first, chat.isSameWorktree,
                agents.contains(chat.agent), Report.Destination.supportedAgents.contains(chat.agent),
                !chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return Report.Destination(agent: chat.agent, chat: id, title: chat.title)
        }

        func startsNewChats(_ agent: String) -> Bool { newChats?.contains(agent) ?? true }

        /// Some agent has an open chat or can start a new one, so there's something to pick.
        var offersDestination: Bool {
            agents.contains { agent in startsNewChats(agent) || chats.contains { $0.agent == agent } }
        }
    }

    /// The agent's name as the user knows it.
    static func agentName(_ agent: String) -> String {
        switch agent {
        case "claude": "Claude Code"
        case "codex": "Codex"
        default: agent
        }
    }

    /// Which side proves it holds the token.
    ///
    /// Each side's proof is made differently, so neither can be passed off as the other's.
    enum Side: String, Sendable {
        case hub
        case app
    }

    /// Proof of holding `token` on one connection, made from both sides' random values, so it
    /// can't be used again on another.
    static func proof(_ side: Side, token: String, appNonce: String, hubNonce: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(
            for: Data("\(side.rawValue)|\(appNonce)|\(hubNonce)".utf8),
            using: SymmetricKey(data: Data(token.utf8))
        )
        return Data(code).map { String(format: "%02x", $0) }.joined()
    }

    /// A fresh random value for one connection.
    static func nonce() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }

    /// The app's proof for its next line, when the challenge proves that what answered holds
    /// `token`; nil when it doesn't, or turned the app down.
    static func appProof(after challenge: Challenge, to hello: Hello, token: String) -> String? {
        guard let proof = challenge.proof, !challenge.nonce.isEmpty,
            isSame(proof, Self.proof(.hub, token: token, appNonce: hello.nonce, hubNonce: challenge.nonce))
        else { return nil }
        return Self.proof(.app, token: token, appNonce: hello.nonce, hubNonce: challenge.nonce)
    }

    /// Compares proofs in time that doesn't depend on where they differ.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// How the opening of an exchange went.
    private enum Greeting: Sendable {
        /// The hub proved itself; the app's proof for its next line.
        case proven(String)
        /// The hub doesn't know this app, such as one set up by another Mac.
        case refused
        /// Something that isn't this app's hub answered, or nothing did.
        case notTheHub
    }

    /// Opens the exchange on `line`: the app says who it is and checks the hub's proof.
    private static func greet(_ line: Line, device: String, bundleID: String, token: String) async -> Greeting {
        let hello = Hello(device: device, bundleID: bundleID, nonce: nonce())
        let helloData: Data
        do {
            helloData = try encode(hello)
        } catch {
            Log.hubLink.error("Couldn't write the hello: \(error.localizedDescription, privacy: .public)")
            return .notTheHub
        }
        guard await line.send(helloData), let data = await line.read() else { return .notTheHub }
        let challenge: Challenge
        do {
            challenge = try decode(Challenge.self, from: data)
        } catch {
            Log.hubLink.error("Couldn't read the hub's challenge: \(error.localizedDescription, privacy: .public)")
            return .notTheHub
        }
        if let refused = challenge.refused {
            Log.hubLink.notice("The hub turned down the app: \(refused, privacy: .public)")
            return .refused
        }
        guard let proof = appProof(after: challenge, to: hello, token: token) else {
            Log.hubLink.notice("What answered didn't prove it's this app's hub")
            return .notTheHub
        }
        return .proven(proof)
    }

    /// One address's try at reaching the hub.
    private struct Attempt: Sendable {
        var host: String
        var line: Line
        /// Nil when nothing answered at the address.
        var greeting: Greeting?
    }

    /// How reaching the hub at its addresses went.
    private struct Reached: Sendable {
        /// The open line to the hub and the app's proof for its next line.
        ///
        /// Nil when no address proved to be the hub.
        var hub: (line: Line, proof: String)?
        /// How it went, when `hub` is nil.
        var failure = Outcome.unreachable
        /// Something answered at a local address, so iOS has allowed local network access.
        ///
        /// An answer over Tailscale doesn't show that.
        var answeredLocally = false
    }

    /// Tries every address of the hub at the same time and keeps the first that proves it is the
    /// hub.
    ///
    /// A phone on the Mac's network gets its answer there, and a phone away from it gets its
    /// answer over Tailscale. Neither waits for the other route's addresses to fail first. The
    /// Tailscale address waits 8 seconds at most: only a local address can be held up by iOS
    /// asking about local network access.
    private static func reach(
        _ address: Address,
        bundleID: String,
        token: String,
        port: NWEndpoint.Port,
        patience: TimeInterval
    ) async -> Reached {
        let tailscaleHost = address.tailscaleHost
        return await withTaskGroup(of: Attempt.self) { group in
            for host in address.endpoints {
                group.addTask {
                    let line = Line(host: host, port: port)
                    guard await line.open(patience: host == tailscaleHost ? min(patience, 8) : patience) else {
                        Log.hubLink.info("Couldn't reach the hub at \(host, privacy: .private)")
                        line.close()
                        return Attempt(host: host, line: line, greeting: nil)
                    }
                    // Something else may answer at an old address; the hub may be at another one.
                    let greeting = await greet(line, device: address.device, bundleID: bundleID, token: token)
                    if case .proven = greeting {} else { line.close() }
                    return Attempt(host: host, line: line, greeting: greeting)
                }
            }
            var reached = Reached()
            for await attempt in group {
                guard let greeting = attempt.greeting else { continue }
                if attempt.host != tailscaleHost { reached.answeredLocally = true }
                switch greeting {
                case .proven(let proof):
                    // The hub can answer at more than one address; the first is enough, and the
                    // tries still under way end.
                    if reached.hub == nil {
                        reached.hub = (attempt.line, proof)
                        group.cancelAll()
                    } else {
                        attempt.line.close()
                    }
                case .refused:
                    reached.failure = .refused
                case .notTheHub:
                    if reached.failure == .unreachable { reached.failure = .interrupted }
                }
            }
            return reached
        }
    }

    /// Asks the hub which chats a report from this app can go to.
    ///
    /// `list` is nil when the hub can't be reached or turns the question down.
    static func requestChats(
        bundleID: String,
        address: Address,
        sourceFile: String?,
        patience: TimeInterval,
        firstReportChatID: String? = nil
    ) async
        -> (list: ChatList?, answeredLocally: Bool)
    {
        guard let token = address.token, let port = NWEndpoint.Port(rawValue: address.port) else { return (nil, false) }
        let reached = await reach(address, bundleID: bundleID, token: token, port: port, patience: patience)
        guard let (line, proof) = reached.hub else { return (nil, reached.answeredLocally) }
        defer { line.close() }
        let request: Data
        do {
            request = try encode(
                ChatsRequest(
                    device: address.device,
                    bundleID: bundleID,
                    proof: proof,
                    sourceFile: sourceFile,
                    firstReportChatID: firstReportChatID
                )
            )
        } catch {
            Log.hubLink.error("Couldn't write the chats request: \(error.localizedDescription, privacy: .public)")
            return (nil, reached.answeredLocally)
        }
        guard await line.send(request), let data = await line.read() else { return (nil, reached.answeredLocally) }
        do {
            let list = try decode(ChatList.self, from: data)
            if let refused = list.refused {
                Log.hubLink.notice("The hub turned down the chats request: \(refused, privacy: .public)")
                return (nil, reached.answeredLocally)
            }
            return (list, reached.answeredLocally)
        } catch {
            Log.hubLink.error("Couldn't read the hub's chat list: \(error.localizedDescription, privacy: .public)")
            return (nil, reached.answeredLocally)
        }
    }

    /// How an attempt to deliver went, kept so the phone can say why a report isn't on the Mac.
    enum Outcome: String, Codable, Sendable {
        /// The Mac has every report it was offered.
        case delivered
        /// No hub has set this app up yet.
        case noHub
        /// The hub couldn't be reached at any of its addresses.
        case unreachable
        /// The hub turned the reports down, such as for a token from an older hub.
        case refused
        /// The connection ended before the hub confirmed.
        case interrupted
    }

    /// One line of JSON, ending in a newline.
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder.encode(value)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Delivers the reports the Mac hasn't confirmed. `patience` is how long to wait for the
    /// connection, which includes iOS asking about local network access the first time.
    ///
    /// Returns how it went, the reports the Mac now has, and whether something answered at a
    /// local address. Runs off the main actor.
    @concurrent
    static func deliver(
        _ reports: [OfferedReport],
        bundleID: String,
        address: Address,
        files: @Sendable (_ reportID: String) -> [String: Data],
        patience: TimeInterval
    ) async -> (outcome: Outcome, delivered: [String], answeredLocally: Bool) {
        guard let token = address.token, let port = NWEndpoint.Port(rawValue: address.port) else {
            return (.refused, [], false)
        }
        let reached = await reach(address, bundleID: bundleID, token: token, port: port, patience: patience)
        guard let (line, proof) = reached.hub else { return (reached.failure, [], reached.answeredLocally) }
        defer { line.close() }
        let sent = await send(
            reports,
            on: line,
            proof: proof,
            device: address.device,
            bundleID: bundleID,
            files: files
        )
        return (sent.outcome, sent.delivered, reached.answeredLocally)
    }

    /// Steps 2 to 5 on a line whose hub has proven itself: the offer, the hub's answer, the
    /// reports it wants and its reply.
    private static func send(
        _ reports: [OfferedReport],
        on line: Line,
        proof: String,
        device: String,
        bundleID: String,
        files: @Sendable (_ reportID: String) -> [String: Data]
    ) async -> (outcome: Outcome, delivered: [String]) {
        // Even the hub is only trusted with the reports it was offered: an ID it makes up could
        // name a folder outside the reports folder.
        let offered = Set(reports.map(\.id))
        let offer: Data
        do {
            offer = try encode(Offer(device: device, bundleID: bundleID, proof: proof, reports: reports))
        } catch {
            Log.hubLink.error("Couldn't write the offer: \(error.localizedDescription, privacy: .public)")
            return (.interrupted, [])
        }
        guard await line.send(offer), let answerData = await line.read() else { return (.interrupted, []) }
        let answer: Answer
        do {
            answer = try decode(Answer.self, from: answerData)
        } catch {
            Log.hubLink.error("Couldn't read the hub's answer: \(error.localizedDescription, privacy: .public)")
            return (.interrupted, [])
        }
        var delivered = answer.delivered.filter(offered.contains)
        if let refused = answer.refused {
            Log.hubLink.notice("The hub turned down the reports: \(refused, privacy: .public)")
            return (.refused, delivered)
        }
        guard !answer.wanted.isEmpty else { return (.delivered, delivered) }
        guard Set(answer.wanted).isSubset(of: offered) else {
            Log.hubLink.error("The hub asked for a report it wasn't offered")
            return (.refused, delivered)
        }
        for id in answer.wanted {
            let upload: Data
            do {
                upload = try encode(Upload(id: id, files: files(id)))
            } catch {
                Log.hubLink.error(
                    "Couldn't write report \(id, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                return (.interrupted, delivered)
            }
            guard await line.send(upload) else { return (.interrupted, delivered) }
        }
        guard let replyData = await line.read() else { return (.interrupted, delivered) }
        let reply: Reply
        do {
            reply = try decode(Reply.self, from: replyData)
        } catch {
            Log.hubLink.error("Couldn't read the hub's reply: \(error.localizedDescription, privacy: .public)")
            return (.interrupted, delivered)
        }
        delivered += reply.delivered.filter(offered.contains)
        return (offered.isSubset(of: Set(delivered)) ? .delivered : .interrupted, delivered)
    }

    /// A connection that sends and reads whole lines.
    ///
    /// Thread safety: `buffer` is read and written only on `queue`. The connection is
    /// Sendable, and everything else is a `let`.
    private final class Line: Sendable {
        /// Every connection's callbacks run on this queue, at background priority.
        private static let network = DispatchQueue(label: "Redline.link", qos: .utility)

        private let connection: NWConnection
        private let queue = DispatchQueue(label: "Redline.link.line", target: Line.network)
        nonisolated(unsafe) private var buffer = Data()

        /// The longest line the hub sends.
        ///
        /// An answer, a reply or a list of chats takes a few kilobytes. Anything longer isn't from
        /// the hub, and isn't kept in memory.
        static let longestLine = 1 << 20

        init(host: String, port: NWEndpoint.Port) {
            connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        }

        /// Waits for the connection. `.waiting` (no route yet, or iOS still asking about local
        /// network access) keeps waiting until `patience` runs out.
        ///
        /// A connection that doesn't open, or whose task is cancelled, is cancelled too.
        func open(patience: TimeInterval) async -> Bool {
            guard !Task.isCancelled else {
                connection.cancel()
                return false
            }
            let once = Once<Bool>()
            let opened = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    once.set(continuation)
                    once.resume(false, after: .seconds(patience))
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            once.resume(true)
                        case .failed, .cancelled:
                            once.resume(false)
                        case .setup, .preparing, .waiting:
                            break  // Keep waiting until patience runs out.
                        @unknown default:
                            break
                        }
                    }
                    connection.start(queue: queue)
                }
            } onCancel: {
                connection.cancel()  // Leads to .cancelled, which resumes once.
            }
            // A connection left waiting keeps retrying until it is cancelled.
            if !opened { connection.cancel() }
            return opened
        }

        /// Sends one line.
        ///
        /// False when it couldn't be sent or the task was cancelled.
        func send(_ data: Data) async -> Bool {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    connection.send(
                        content: data,
                        completion: .contentProcessed { error in
                            continuation.resume(returning: error == nil)
                        }
                    )
                }
            } onCancel: {
                connection.cancel()  // The pending send then completes with an error.
            }
        }

        /// The next line, without its newline; nil when the connection ends first, the line is too
        /// long, the task is cancelled or 30 seconds pass.
        func read() async -> Data? {
            let once = Once<Data?>()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    once.set(continuation)
                    once.resume(nil, after: .seconds(30))
                    queue.async {
                        if let line = self.takeLine() {
                            once.resume(line)
                        } else {
                            self.receive(once)
                        }
                    }
                }
            } onCancel: {
                connection.cancel()  // The pending receive then completes with an error.
            }
        }

        func close() {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }

        private func receive(_ once: Once<Data?>) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) {
                [self] data, _, isComplete, error in
                queue.async {
                    if let data { self.buffer.append(data) }
                    if let line = self.takeLine() {
                        once.resume(line)
                    } else if isComplete || error != nil || self.buffer.count > Self.longestLine {
                        once.resume(nil)
                    } else {
                        self.receive(once)
                    }
                }
            }
        }

        private func takeLine() -> Data? {
            dispatchPrecondition(condition: .onQueue(queue))
            guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
            let line = buffer[..<newline]
            buffer.removeSubrange(...newline)
            return Data(line)
        }
    }
}
#endif
