#if os(macOS)
import Foundation

enum SimulatorCommand {
    static let help = """
        redline sim catalog | status
        redline sim create --type <model> --runtime <runtime>
        redline sim run --id <request> --session <session> --agent <name> --task <title>
            --project <.xcodeproj or .xcworkspace> --scheme <scheme> --type <model> --runtime <runtime> [--wait <seconds>]
            [--companion-type <model> --companion-runtime <runtime>]\n        redline sim cancel | finish | retry <run UUID>
        redline sim snapshot <run UUID> primary | companion
        redline sim track <run UUID> <filename in Scratch>
        redline sim end <session>
        """

    struct Reply: Encodable {
        let run: SimulatorRun
        let folder: String
    }

    static func execute(_ args: [String], store: RunStore) throws -> Data {
        let xcode = RunXcode(store: store)
        func options(_ keys: Set<String>) throws -> [String: String] {
            var result = [String: String]()
            var rest = args.dropFirst()
            while let flag = rest.popFirst() {
                guard keys.contains(flag), result[flag] == nil, let value = rest.popFirst(),
                    !value.isEmpty, !value.hasPrefix("--")
                else { throw RunProblem(help) }
                result[flag] = value
            }
            return result
        }
        func reply(_ run: SimulatorRun) throws -> Data {
            try HubPaths.encoder.encode(Reply(run: run, folder: store.folder(run.id).path(percentEncoded: false)))
        }
        switch args.first {
        case "catalog" where args.count == 1: return try HubPaths.encoder.encode(xcode.inventory().profiles)
        case "status" where args.count == 1: return try HubPaths.encoder.encode(store.read())
        case "run", "create":
            let create = args.first == "create"
            let flags = try options(
                create
                    ? ["--type", "--runtime"]
                    : [
                        "--type", "--runtime", "--project", "--scheme", "--agent", "--session", "--id", "--task",
                        "--wait", "--companion-type", "--companion-runtime",
                    ]
            )
            guard let type = flags["--type"], let runtime = flags["--runtime"] else { throw RunProblem(help) }
            let profile = SimulatorProfile(type: type, runtime: runtime)
            if create { return try HubPaths.encoder.encode(xcode.create(profile)) }
            guard let key = flags["--id"], let session = flags["--session"], let agent = flags["--agent"],
                let task = flags["--task"], let project = flags["--project"], let scheme = flags["--scheme"],
                let wait = Int(flags["--wait"] ?? "0"), (0...86400).contains(wait)
            else { throw RunProblem(help) }
            let url = URL(filePath: project).standardizedFileURL.resolvingSymlinksInPath()
            guard ["xcodeproj", "xcworkspace"].contains(url.pathExtension),
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { throw RunProblem("Specify an existing Xcode project or workspace.") }
            let companion: SimulatorProfile?
            switch (flags["--companion-type"], flags["--companion-runtime"]) {
            case (let type?, let runtime?): companion = SimulatorProfile(type: type, runtime: runtime)
            case (nil, nil): companion = nil
            default: throw RunProblem("Specify both the companion type and its runtime.")
            }
            let job = RunRequest(
                key: key,
                session: session,
                agent: agent,
                task: task,
                project: url.path(percentEncoded: false),
                scheme: scheme,
                profile: profile,
                companion: companion
            )
            return try reply(store.request(job, wait: TimeInterval(wait)))
        case "snapshot" where args.count == 3:
            guard let id = UUID(uuidString: args[1]), ["primary", "companion"].contains(args[2])
            else { throw RunProblem(help) }
            let ledger = try store.read()
            let run = ledger.runs[try ledger.index(id)]
            guard let member = args[2] == "primary" ? run.device : run.companionDevice else {
                throw RunProblem("The run does not have this simulator.")
            }
            let image = try xcode.snapshot(run, member: member)
            try store.checkFolder(id)
            let file = store.folder(id).appending(component: "\(args[2])-\(UUID().uuidString).png")
            try image.write(to: file, options: .withoutOverwriting)
            return try HubPaths.encoder.encode(["snapshot": file.path(percentEncoded: false)])
        case "cancel", "finish", "retry", "track":
            guard args.count == (args.first == "track" ? 3 : 2), let id = UUID(uuidString: args[1])
            else { throw RunProblem(help) }
            if args.first == "cancel" { return try reply(store.cancel(id)) }
            if args.first == "track" {
                try store.track(id, name: args[2])
                let ledger = try store.read()
                return try reply(ledger.runs[ledger.index(id)])
            }
            return try reply(store.finish(id, retry: args.first == "retry"))
        case "end" where args.count == 2:
            try store.end(args[1])
            return try HubPaths.encoder.encode(["ended": args[1]])
        default: throw RunProblem(help)
        }
    }
}
#endif
