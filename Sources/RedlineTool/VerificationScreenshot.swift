#if os(macOS)
import Foundation

extension VerificationRequest {
    /// A single PNG of a registered fixture can use the same app-side renderer on either platform.
    static func screenshot(
        _ arguments: [String],
        at directory: URL,
        config: Configuration,
        native: Bool
    ) -> (VerificationRender, [String], [String: String])? {
        var input = arguments.dropFirst()
        guard let fixture = input.popFirst(), !fixture.isEmpty, !fixture.hasPrefix("-"), fixture != "all",
            !fixture.hasPrefix("_"), !fixture.hasPrefix("preview.")
        else { return nil }
        var options: [String: String] = [:]
        var flags: [String: String] = [:]
        var dark = false
        var command = ["render", fixture]
        while let key = input.popFirst() {
            if key == "--dark" && !dark {
                dark = true
                command.append(key)
                continue
            }
            guard let value = input.popFirst(), !value.isEmpty, !value.hasPrefix("-") else { return nil }
            if !native && ["--prefer", "--require", "--wait"].contains(key), flags[key] == nil {
                flags[key] = value
            } else {
                guard ["--device", "--settle", "--png", "--idiom"].contains(key), options[key] == nil else {
                    return nil
                }
                options[key] = value
                command += [key, value]
            }
        }
        let device = options["--device"] ?? config.device ?? "iphone"
        let idiom = options["--idiom"] ?? config.idiom ?? (device == "ipad" ? "pad" : "phone")
        let settle = options["--settle"].map { Double($0) ?? -1 } ?? config.settle ?? 0
        guard let path = options["--png"], path.lowercased().hasSuffix(".png"),
            ["iphone", "iphone-small", "iphone-max", "ipad"].contains(device),
            idiom == (device == "ipad" ? "pad" : "phone"), (0...10_000).contains(settle)
        else { return nil }
        let base = URL(filePath: directory.path, directoryHint: .isDirectory)
        let output = URL(filePath: path, relativeTo: base).absoluteURL.standardizedFileURL
        if !native && options["--idiom"] == nil && config.idiom == nil {
            command += ["--idiom", idiom]
        }
        let render = VerificationRender(
            fixture: fixture,
            output: output,
            dark: dark,
            settle: settle,
            idiom: idiom == "pad" ? "auto" : idiom,
            device: device
        )
        return (render, command, flags)
    }
}

extension VerificationCommand {
    /// Only a missing installation needs a build.
    static func hasRenderHost(
        for root: URL,
        cache: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/simless")
    ) -> Bool {
        struct State: Decodable {
            struct Slot: Decodable {
                let worktree: String
                let kind: String?
            }
            let slots: [Slot]
        }
        let key = SimlessLease.worktreeKey(root)
        guard
            FileManager.default.fileExists(
                atPath: cache.appending(path: "work/\(key)-\(root.lastPathComponent)/settings.json").path
            ),
            let data = try? Data(contentsOf: cache.appending(component: "state.json")),
            let state = try? JSONDecoder().decode(State.self, from: data)
        else { return false }
        return state.slots.contains {
            $0.kind == nil && FileStamp.physicalPath($0.worktree) == FileStamp.physicalPath(root.path)
        }
    }
}
#endif
