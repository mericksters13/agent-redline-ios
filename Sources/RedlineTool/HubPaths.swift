#if os(macOS)
import Foundation

/// Where the tool keeps things on the Mac.
///
/// - `inbox/<bundle ID>/<report>/`: reports taken off phones and simulators. Each holds the
///   report's own files (`report.json`, `report.md`, snapshots) and the hub's: `source.json`
///   (where it came from), `claim.json` (the chat that took it, with `.claim.lock` held while one
///   is taken), `to.json` (the chat it's addressed to), `delivery.json` (where the hub sent it),
///   and for a chat the hub started, `new-chat-output.jsonl` and `answer.md`. A report is filled
///   under `.incoming-<name>-<UUID>` and renamed into place whole.
/// - `hub/chats/<chat>.json`: the open chats, written by their MCP copies, hooks and waits
/// - `hub/state.json`: which reports each phone and simulator app has already given
/// - `hub/tokens.json`: the token each app on each phone was given; secret
/// - `hub/remote-host.txt`: optional private Tailscale address provisioned to paired phone apps
/// - `hub/started-chats.json`: the chats the hub started for the phone's "New chat" picks
/// - `hub/projects.json`: the apps chats have worked on, which the hub keeps watching, with
///   `hub/projects.lock` held while a chat adds its apps
/// - `hub/status.json`, `hub/hub.pid`, `hub/hub.log` (and `hub/hub.log.1`): for `redline status`
///   and the panel; the hub holds a lock on `hub.pid` while it runs
struct HubPaths: Sendable {
    let root: URL

    /// Under the home folder in `HOME`, as the agents' settings and the installer's paths are:
    /// Foundation's Application Support folder is always the account's own.
    static let standard = HubPaths(
        root: AgentSettings.homeDirectory().appending(
            path: "Library/Application Support/Redline",
            directoryHint: .isDirectory
        )
    )

    var inbox: URL { root.appending(path: "inbox", directoryHint: .isDirectory) }
    var hub: URL { root.appending(path: "hub", directoryHint: .isDirectory) }
    var state: URL { hub.appending(path: "state.json") }
    var status: URL { hub.appending(path: "status.json") }
    var pid: URL { hub.appending(path: "hub.pid") }
    var log: URL { hub.appending(path: "hub.log") }
    var remoteHost: URL { hub.appending(path: "remote-host.txt") }
    /// The token each app on each phone was given; secret, readable only by the user.
    var tokens: URL { hub.appending(path: "tokens.json") }

    /// How the hub and the chats write their JSON files: ISO 8601 dates, pretty-printed with
    /// sorted keys, so people can read them.
    ///
    /// Dates keep their milliseconds, so reports received in the same second stay in order.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(preciseDates))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    /// Reads dates with or without milliseconds, so files saved before they were kept still load.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? preciseDates.parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
        }
        return decoder
    }()

    private static let preciseDates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
#endif
