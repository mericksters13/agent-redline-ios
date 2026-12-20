#if os(macOS)
import Darwin
import Foundation

/// A project can use the kit that shipped in the Mac app without tying builds to this Mac.
struct SetupProjectKit: Sendable {
    let folder: URL
    private let files: [String: Data]
    private let directories = ["", "Sources", "Sources/Redline"]
    // Xcode can create these empty directories when it resolves a local package.
    private let generated = [".swiftpm/xcode", ".swiftpm"]

    private static let manifest = """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "Redline",
            platforms: [.iOS(.v18)],
            products: [.library(name: "Redline", targets: ["Redline"])],
            targets: [
                .target(name: "Redline", swiftSettings: [.define("REDLINE", .when(configuration: .debug))])
            ]
        )

        """

    var preview: String {
        "Redline/\nCopy \(files.count - 2) kit source files, Package.swift and LICENSE from this Mac app. "
            + "The tools run in Debug builds only. This copy won’t update automatically."
    }

    init(from bundle: URL, project: SetupProjectFile) throws {
        folder = project.root.appending(path: "Redline", directoryHint: .isDirectory)
        let issue = RunProblem("This copy of Redline is missing the test report kit. Reinstall the Mac app.")
        let source = bundle.appending(path: "Sources/Redline")
        let names = try FileManager.default.contentsOfDirectory(atPath: source.path)
        var contents = [
            "Package.swift": Data(Self.manifest.utf8),
            "LICENSE": try SetupProjectFile.read(bundle.appending(path: "LICENSE")),
        ]
        for name in names where name.hasSuffix(".swift") && !name.hasPrefix(".") {
            let data = try SetupProjectFile.read(source.appending(component: name))
            guard let text = String(data: data, encoding: .utf8),
                name == "Redline.swift"
                    ? text.contains("#if REDLINE") && text.contains("-> some View { self }")
                    : (text.hasPrefix("#if REDLINE\n") || text.hasPrefix("#if REDLINE && canImport(UIKit)\n"))
                        && text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"),
                name != "HubLink.swift" || text.contains("firstReportChatID")
            else { throw issue }
            contents["Sources/Redline/" + name] = data
        }
        guard contents["Sources/Redline/Redline.swift"] != nil, contents["Sources/Redline/HubLink.swift"] != nil
        else { throw issue }
        files = contents
        guard
            !project.objects.values.contains(where: {
                ($0["relativePath"] as? String)?.lowercased().split(separator: "/").last == "redline"
                    || ($0["isa"] as? String == "PBXNativeTarget" && ($0["name"] as? String)?.lowercased() == "redline")
            })
        else { throw RunProblem("A target or local package already uses the name Redline.") }
        for (id, object) in project.objects where object["isa"] as? String == "PBXFileSystemSynchronizedRootGroup" {
            guard let group = project.pbx.path(of: id), separate(from: group) else {
                throw RunProblem("An Xcode source folder would include the kit. Choose the published package.")
            }
        }
    }

    /// A synchronized folder or XcodeGen source path must not pick up the package as app code.
    func separate(from url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
        let target = folder.path.lowercased() + "/"
        return !path.hasPrefix(target) && !target.hasPrefix(path)
    }

    func checkDestination() throws {
        var info = stat()
        guard
            folder.deletingLastPathComponent().resolvingSymlinksInPath().path
                == folder.deletingLastPathComponent().path,
            lstat(folder.path, &info) == -1, errno == ENOENT
        else {
            throw RunProblem("Redline already exists in this folder. Choose the published package or review it first.")
        }
    }

    func install() throws {
        try checkDestination()
        let fm = FileManager.default
        var created = [URL]()
        var written = [String]()
        do {
            for name in directories {
                let directory = folder.appending(path: name, directoryHint: .isDirectory)
                try fm.createDirectory(at: directory, withIntermediateDirectories: false)
                created.append(directory)
            }
            for (name, bytes) in files {
                let file = folder.appending(path: name)
                guard file.resolvingSymlinksInPath().path == file.path else { throw changed }
                try bytes.write(to: file, options: .withoutOverwriting)
                written.append(name)
            }
        } catch {
            for name in written { try? removeFile(name) }
            for url in created.reversed() { _ = rmdir(url.path) }
            throw error
        }
    }

    private var changed: RunProblem {
        RunProblem("The local Redline package changed. Review its files before undoing setup.")
    }

    func checkForChanges() throws {
        let entries = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        guard Set(entries).subtracting(generated) == Set(files.keys).union(directories.dropFirst()) else {
            throw changed
        }
        for name in generated where entries.contains(name) {
            let directory = folder.appending(path: name)
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else { throw changed }
        }
        for (name, bytes) in files {
            guard try SetupProjectFile.read(folder.appending(path: name)) == bytes else { throw changed }
        }
    }

    /// Never recursively delete a directory that might have acquired another file.
    func remove() throws {
        for name in generated {
            let url = folder.appending(path: name)
            guard url.resolvingSymlinksInPath().path == url.path, rmdir(url.path) == 0 || errno == ENOENT else {
                throw changed
            }
        }
        for name in files.keys { try removeFile(name) }
        for name in directories.reversed() {
            guard rmdir(folder.appending(path: name).path) == 0 else { throw changed }
        }
    }

    private func removeFile(_ name: String) throws {
        let file = folder.appending(path: name)
        guard try SetupProjectFile.read(file) == files[name], unlink(file.path) == 0 else { throw changed }
    }
}
#endif
