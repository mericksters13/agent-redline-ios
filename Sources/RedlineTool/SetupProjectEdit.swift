#if os(macOS)
import Foundation

/// An app change the user can review and undo.
struct SetupProjectEdit: Sendable {
    struct Change: Sendable {
        let file: URL
        let before: Data
        let after: Data
        let description: String

        func write(undo: Bool) throws {
            let expected = undo ? after : before
            let replacement = undo ? before : after
            guard try SetupProjectFile.read(file) == expected else {
                throw RunProblem("\(file.lastPathComponent) changed. Review it before continuing.")
            }
            try replacement.write(to: file, options: .atomic)
        }
    }

    let root: URL
    let changes: [Change]
    var kit: SetupProjectKit?

    var preview: String {
        let files = changes.map { "\($0.file.path.dropFirst(root.path.count + 1))\n\($0.description)" }
        return (files + [kit?.preview].compactMap { $0 }).joined(separator: "\n\n")
    }

    func apply() throws {
        try checkForConflicts()
        try kit?.install()
        var written = 0
        do {
            for change in changes {
                try change.write(undo: false)
                written += 1
            }
        } catch {
            try undo(changes.prefix(written))
            throw error
        }
    }

    func undo() throws {
        try undo(changes[...])
    }

    private func undo(_ changes: ArraySlice<Change>) throws {
        try kit?.checkForChanges()
        var failure: Error?
        for change in changes.reversed() {
            do { try change.write(undo: true) } catch { failure = error }
        }
        if let failure { throw failure }
        try kit?.remove()
    }

    func checkForConflicts() throws {
        let fm = FileManager.default
        try kit?.checkDestination()
        for change in changes {
            guard change.file.path.hasPrefix(root.path + "/"), try SetupProjectFile.read(change.file) == change.before,
                fm.isWritableFile(atPath: change.file.path)
            else { throw RunProblem("Check changes and access to \(change.file.lastPathComponent) before continuing.") }
        }
        var directory = root
        while directory.path != "/" {
            if fm.fileExists(atPath: directory.appending(component: ".git").path) {
                let files =
                    changes.map { String($0.file.path.dropFirst(root.path.count + 1)) }
                    + [kit?.folder.lastPathComponent].compactMap { $0 }
                let status = CommandOutput.run(
                    URL(filePath: "/usr/bin/git"),
                    [
                        "--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false", "status",
                        "--porcelain", "--",
                    ] + files,
                    directory: root
                )
                guard status == "" else {
                    throw RunProblem(
                        "Review your uncommitted changes to the app or project first. Redline left them untouched."
                    )
                }
                return
            }
            directory = directory.deletingLastPathComponent()
        }
    }
}

extension SetupProject {
    /// Nil means the selected target already has the library and modifier.
    func integration(bundledKit: URL? = nil) throws -> SetupProjectEdit? {
        guard Update.version(inTag: minimumOS) != nil, !Update.isNewer("18.0", than: minimumOS) else {
            throw RunProblem(
                "Reports need an iOS 18 or later target. Redline will leave your deployment target unchanged."
            )
        }
        let file = try SetupProjectFile(targetProject ?? project)
        let targets = file.objects.filter {
            $0.value["isa"] as? String == "PBXNativeTarget" && $0.value["name"] as? String == name
        }
        guard targets.count == 1, let (id, target) = targets.first,
            try file.apps(in: project).contains(self)
        else { throw RunProblem("The app changed. Choose the project again.") }
        let source = try file.appSource(target: id)
        let linked = (target["packageProductDependencies"] as? [String] ?? []).first {
            file.objects[$0]?["productName"] as? String == "Redline"
        }
        let imported = source.text.range(of: #"(?m)^\h*import\h+Redline\b"#, options: .regularExpression) != nil
        let annotated = source.text.range(of: #"(?m)^[^/\n]*\.redline\h*\("#, options: .regularExpression) != nil
        if let linked, imported && annotated,
            (target["buildPhases"] as? [String] ?? []).contains(where: { phase in
                file.objects[phase]?["isa"] as? String == "PBXFrameworksBuildPhase"
                    && (file.objects[phase]?["files"] as? [String] ?? []).contains {
                        file.objects[$0]?["productRef"] as? String == linked
                    }
            })
        {
            if let package = file.objects[linked]?["package"] as? String,
                let rule = file.objects[package]?["requirement"] as? [String: String],
                let version = resolvedVersion() ?? rule["version"] ?? rule["minimumVersion"],
                Update.isNewer(Update.version, than: version)
            {
                throw RunProblem(
                    "Update the Redline package in Xcode. Older versions lack the Send test button."
                )
            }
            return nil
        }
        guard linked == nil, !imported, !annotated,
            !file.objects.values.contains(where: {
                ($0["repositoryURL"] as? String)?.contains(Update.repository) == true
                    || $0["productName"] as? String == "Redline"
            })
        else { throw RunProblem("Redline is partly configured. Check the package and app root in Xcode.") }
        guard !FileManager.default.fileExists(atPath: file.root.appending(path: "Project.swift").path) else {
            throw RunProblem("This project uses Tuist. Add Redline to the app in the Tuist manifest.")
        }
        guard file.supportsKit(id) else {
            throw RunProblem(
                "Check that every build targets iOS 18 or later. Redline left your deployment targets unchanged."
            )
        }
        let kit = try bundledKit.map { try SetupProjectKit(from: $0, project: file) }
        var changes = [
            try file.addPackage(to: id, name: name, local: kit != nil),
            try file.addModifier(to: source.url, text: source.text),
        ]
        if let spec = try file.updateSpec(target: name, kit: kit) { changes.append(spec) }
        let edit = SetupProjectEdit(root: file.root, changes: changes, kit: kit)
        try edit.checkForConflicts()
        return edit
    }

    /// Xcode can have a newer version than the minimum in the package reference.
    private func resolvedVersion() -> String? {
        let workspace =
            project.pathExtension == "xcworkspace" ? project : project.appending(path: "project.xcworkspace")
        let file = workspace.appending(path: "xcshareddata/swiftpm/Package.resolved")
        guard let data = try? SetupProjectFile.read(file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let pins = json["pins"] as? [[String: Any]],
            let pin = pins.first(where: { ($0["location"] as? String)?.contains(Update.repository) == true })
        else { return nil }
        return (pin["state"] as? [String: String])?["version"]
    }
}

extension SetupProjectFile {
    static var repository: String { "https://github.com/\(Update.repository).git" }

    /// Inspect only source files listed for the selected app.
    ///
    /// A synchronized group without exceptions is the app directory in recent Xcode templates.
    fileprivate func appSource(target: String) throws -> (url: URL, text: String) {
        let issue = RunProblem("Redline could not identify a single SwiftUI app root. Review the app target in Xcode.")
        func path(_ id: String) throws -> URL {
            guard let file = pbx.path(of: id)?.standardizedFileURL, file.path.hasPrefix(root.path + "/"),
                file.path == file.resolvingSymlinksInPath().path
            else { throw issue }
            return file
        }
        var sources: Set<URL> = []
        for phase in objects[target]?["buildPhases"] as? [String] ?? []
        where objects[phase]?["isa"] as? String == "PBXSourcesBuildPhase" {
            for build in objects[phase]?["files"] as? [String] ?? [] {
                guard let ref = objects[build]?["fileRef"] as? String, let name = objects[ref]?["path"] as? String,
                    name.hasSuffix(".swift")
                else { continue }
                sources.insert(try path(ref))
            }
        }
        for group in objects[target]?["fileSystemSynchronizedGroups"] as? [String] ?? [] {
            guard (objects[group]?["exceptions"] as? [String] ?? []).isEmpty,
                let walk = FileManager.default.enumerator(
                    at: try path(group),
                    includingPropertiesForKeys: [.isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
            else { throw issue }
            for case let url as URL in walk where url.pathExtension == "swift" {
                sources.insert(url.standardizedFileURL)
            }
        }
        var entry: (URL, String)?
        for url in sources {
            let data = try Self.read(url)
            guard let text = String(data: data, encoding: .utf8),
                text.range(
                    of: #"(?m)^\h*@main\s+(?:public\s+|internal\s+)?struct\s+\w+\s*:\s*(?:SwiftUI\.)?App\b"#,
                    options: .regularExpression
                ) != nil
            else { continue }
            guard entry == nil else { throw issue }
            entry = (url, text)
        }
        guard let entry else { throw issue }
        // A shared entry point would add the import to an app without the dependency.
        for (key, other) in objects where other["isa"] as? String == "PBXNativeTarget" && key != target {
            for group in other["fileSystemSynchronizedGroups"] as? [String] ?? [] {
                if let folder = pbx.path(of: group), entry.0.path.hasPrefix(folder.standardizedFileURL.path + "/") {
                    throw issue
                }
            }
            for phase in other["buildPhases"] as? [String] ?? []
            where objects[phase]?["isa"] as? String == "PBXSourcesBuildPhase" {
                for build in objects[phase]?["files"] as? [String] ?? [] {
                    if let ref = objects[build]?["fileRef"] as? String,
                        pbx.path(of: ref)?.standardizedFileURL.path == entry.0.path
                    {
                        throw issue
                    }
                }
            }
        }
        return entry
    }

    fileprivate func addModifier(to url: URL, text: String) throws -> SetupProjectEdit.Change {
        let issue = RunProblem("This app has a custom root. Add the Redline package and modifier in Xcode.")
        guard let swift = text.range(of: #"(?m)^import\h+SwiftUI\h*$"#, options: .regularExpression),
            let scene = text.range(
                of: #"(?m)^\h*@main\s+(?:(?:public|internal)\s+)?struct\s+\w+\s*:\s*(?:SwiftUI\.)?App\s*\{\s*"#
                    + #"var\s+body\s*:\s*some\s+(?:SwiftUI\.)?Scene\s*\{\s*WindowGroup\s*\{\s*"#,
                options: .regularExpression
            ),
            let view = text.range(
                of: #"^[A-Za-z_]\w*\([^()\r\n{}]*\)(?=\s*\}\s*\})"#,
                options: .regularExpression,
                range: scene.upperBound..<text.endIndex
            ),
            swift.upperBound < scene.lowerBound, text.components(separatedBy: "WindowGroup").count == 2,
            !text.contains("/*"), !text.contains("\"\"\""), !text.contains("#if")
        else { throw issue }
        var changed = text
        changed.insert(contentsOf: ".redline()", at: view.upperBound)
        changed.insert(contentsOf: "import Redline" + (text.contains("\r\n") ? "\r\n" : "\n"), at: swift.lowerBound)
        return .init(
            file: url,
            before: Data(text.utf8),
            after: Data(changed.utf8),
            description: "Add import Redline and change the root view to \(text[view]).redline()."
        )
    }
}
#endif
