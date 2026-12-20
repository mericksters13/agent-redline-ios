#if os(macOS)
import Foundation

/// Read the selected project's metadata without running builds, package manifests or project scripts.
struct SetupProject: Hashable, Identifiable, Sendable {
    let project: URL
    let scheme: String
    let name: String
    let bundleID: String
    let minimumOS: String
    let supportsPhone: Bool
    let supportsPad: Bool
    var supportsWatch = false
    var phoneBundleID: String?
    var supportsPhoneReports: Bool { supportsPhone && phoneBundleID == bundleID }
    // The target may belong to a project inside the selected workspace.
    var targetProject: URL?
    var appProject: URL { targetProject ?? project }
    var reportWorktree: String { Worktree.root(of: appProject.path) }
    var id: String { "\(project.path)/\(targetProject?.path ?? "")/\(scheme)/\(name)" }

    static func discover(in url: URL) throws -> [Self] {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let candidates = try containers(in: root)
        var apps: [Self] = []
        for container in candidates {
            let projects = container.pathExtension == "xcworkspace" ? try members(of: container) : [container]
            for project in projects {
                let file = try SetupProjectFile(project)
                apps += try file.apps(in: container)
            }
        }
        guard !apps.isEmpty else {
            throw RunProblem("Choose a project or workspace that contains an iOS app with a Debug configuration.")
        }
        // If a folder contains both a project and its workspace, launch through the workspace.
        let workspaces = apps.filter { $0.project.pathExtension == "xcworkspace" }
        return apps.filter { app in
            app.project.pathExtension == "xcworkspace"
                || !workspaces.contains {
                    $0.targetProject?.path == app.targetProject?.path && $0.name == app.name
                        && $0.bundleID == app.bundleID
                }
        }.sorted { $0.id < $1.id }
    }

    private static func containers(in url: URL, depth: Int = 0) throws -> [URL] {
        if ["xcodeproj", "xcworkspace"].contains(url.pathExtension) { return [url] }
        let items = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        ).filter { item in
            guard
                !["Pods", "Carthage", "DerivedData", "node_modules", "build", "SourcePackages"].contains(
                    item.lastPathComponent
                ),
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            else { return false }
            return values.isDirectory == true && values.isSymbolicLink == false
        }
        let matches = items.filter { ["xcodeproj", "xcworkspace"].contains($0.pathExtension) }
        if !matches.isEmpty || depth >= 2 { return matches.map(\.standardizedFileURL) }
        return items.filter { $0.pathExtension.isEmpty }.flatMap { (try? containers(in: $0, depth: depth + 1)) ?? [] }
    }

    private static func members(of workspace: URL) throws -> [URL] {
        let root = workspace.deletingLastPathComponent()
        let contents = try xml(workspace.appending(path: "contents.xcworkspacedata"))
        var projects: [URL] = []
        for case let file as XMLElement in try contents.nodes(forXPath: "//FileRef") {
            var path = ""
            var node: XMLElement? = file
            while let element = node, let location = element.attribute(forName: "location")?.stringValue {
                let parts = location.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, ["group", "container"].contains(parts[0]) else {
                    path = ""
                    break
                }
                path = String(parts[1]) + (path.isEmpty ? "" : "/" + path)
                if parts[0] == "container" { break }
                node = element.parent as? XMLElement
            }
            let project = root.appending(path: path).standardizedFileURL
            guard project.pathExtension == "xcodeproj", project.path.hasPrefix(root.path + "/"),
                !project.pathComponents.contains("Pods"),
                project.path == project.resolvingSymlinksInPath().path, !projects.contains(project)
            else { continue }
            projects.append(project)
        }
        return projects
    }

    static func xml(_ url: URL) throws -> XMLDocument {
        let data = try SetupProjectFile.read(url)
        guard !data.contains(Data("<!DOCTYPE".utf8)) else { throw RunProblem("Review this XML file in Xcode.") }
        return try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
    }
}

/// The original text stays intact except for the reviewed insertions.
struct SetupProjectFile {
    let project: URL
    let file: URL
    let data: Data
    let rootID: String
    let pbx: ProjectApps.PBXProject
    var objects: [String: [String: Any]] { pbx.objects }
    var root: URL { project.deletingLastPathComponent() }

    init(_ project: URL) throws {
        self.project = project
        file = project.appending(path: "project.pbxproj")
        data = try Self.read(file)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let root = plist["rootObject"] as? String,
            let objects = plist["objects"] as? [String: [String: Any]],
            objects[root]?["isa"] as? String == "PBXProject"
        else { throw RunProblem("Xcode could not read this project.") }
        rootID = root
        var parents: [String: String] = [:]
        for (key, object) in objects {
            for child in object["children"] as? [String] ?? [] { parents[child] = key }
        }
        pbx = ProjectApps.PBXProject(
            objects: objects,
            parents: parents,
            root: project.deletingLastPathComponent(),
            onReadError: nil
        )
    }

    static func read(_ url: URL) throws -> Data {
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
            let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            info.isRegularFile == true, let size = info.fileSize, size <= 16 * 1024 * 1024
        else { throw RunProblem("Check that \(url.lastPathComponent) is a readable project file, not a link.") }
        return try Data(contentsOf: url)
    }

    private func settings(for id: String, named configuration: String) -> [String: String]? {
        func settings(_ id: String) -> [String: String]? {
            let configurations = pbx.configurations(of: objects[id]?["buildConfigurationList"] as? String)
            return configurations.first { $0["name"] as? String == configuration }.map { pbx.settings(of: $0) }
        }
        guard let name = objects[id]?["name"] as? String, let own = settings(id) else { return nil }
        let defaults = ["TARGET_NAME": name, "PRODUCT_NAME": "$(TARGET_NAME)", "CONFIGURATION": configuration]
        return ProjectApps.settings(own, over: ProjectApps.settings(settings(rootID) ?? [:], over: defaults))
    }

    /// Adding a package affects every configuration, including the Release build.
    func supportsKit(_ id: String) -> Bool {
        let configurations = pbx.configurations(of: objects[id]?["buildConfigurationList"] as? String)
        return configurations.allSatisfy { configuration in
            guard let name = configuration["name"] as? String,
                let base = settings(for: id, named: name)
            else { return false }
            return ["iphoneos", "iphonesimulator"].allSatisfy { sdk in
                let settings = ProjectApps.settings(base, sdk: sdk, configuration: name)
                guard let value = settings["IPHONEOS_DEPLOYMENT_TARGET"],
                    let minimum = ProjectApps.expand(value, with: settings),
                    Update.version(inTag: minimum) != nil
                else { return false }
                return !Update.isNewer("18.0", than: minimum)
            }
        }
    }

    func apps(in container: URL) throws -> [SetupProject] {
        let schemes = try sharedSchemes(in: container)
        var choices: [SetupProject] = []
        for id in objects[rootID]?["targets"] as? [String] ?? [] {
            guard let target = objects[id], target["isa"] as? String == "PBXNativeTarget",
                target["productType"] as? String == "com.apple.product-type.application",
                let name = target["name"] as? String, !name.isEmpty, let combined = settings(for: id, named: "Debug")
            else { continue }
            let settings = ProjectApps.settings(combined, sdk: "iphonesimulator", configuration: "Debug")
            func resolve(_ key: String) -> String? {
                settings[key].flatMap { ProjectApps.expand($0, with: settings) }
            }
            guard (resolve("SDKROOT") ?? "iphoneos").hasPrefix("iphone"),
                let bundle = resolve("PRODUCT_BUNDLE_IDENTIFIER"), !bundle.isEmpty,
                bundle.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
            else { continue }
            let families = (resolve("TARGETED_DEVICE_FAMILY") ?? "1,2").split(whereSeparator: { !$0.isNumber })
            guard families.contains("1") || families.contains("2") else { continue }
            let device = ProjectApps.settings(combined, sdk: "iphoneos", configuration: "Debug")
            let deviceBundle = device["PRODUCT_BUNDLE_IDENTIFIER"].flatMap { ProjectApps.expand($0, with: device) }
            let watch = (target["buildPhases"] as? [String] ?? []).contains { phaseID in
                guard let phase = objects[phaseID], phase["isa"] as? String == "PBXCopyFilesBuildPhase",
                    let folder = phase["dstPath"] as? String, folder.hasSuffix("/Watch"),
                    let files = phase["files"] as? [String]
                else { return false }
                return !files.isEmpty
            }
            for scheme in schemes[id] ?? [name] {
                choices.append(
                    SetupProject(
                        project: container,
                        scheme: scheme,
                        name: name,
                        bundleID: bundle,
                        minimumOS: resolve("IPHONEOS_DEPLOYMENT_TARGET") ?? "",
                        supportsPhone: families.contains("1"),
                        supportsPad: families.contains("2"),
                        supportsWatch: watch,
                        phoneBundleID: deviceBundle,
                        targetProject: project
                    )
                )
            }
        }
        return choices
    }

    private func sharedSchemes(in container: URL) throws -> [String: Set<String>] {
        var byTarget: [String: Set<String>] = [:]
        for bundle in Set([project, container]) {
            let folder = bundle.appending(path: "xcshareddata/xcschemes")
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "xcscheme" {
                let document = try SetupProject.xml(file)
                let launch = try document.nodes(forXPath: "//LaunchAction/BuildableProductRunnable/BuildableReference")
                let builds =
                    launch.isEmpty
                    ? try document.nodes(forXPath: "//BuildActionEntry[@buildForRunning='YES']/BuildableReference")
                    : launch
                for case let ref as XMLElement in builds {
                    if let location = ref.attribute(forName: "ReferencedContainer")?.stringValue,
                        !location.hasSuffix(project.lastPathComponent)
                    {
                        continue
                    }
                    if let id = ref.attribute(forName: "BlueprintIdentifier")?.stringValue {
                        byTarget[id, default: []].insert(file.deletingPathExtension().lastPathComponent)
                    }
                }
            }
        }
        return byTarget
    }
}
#endif
