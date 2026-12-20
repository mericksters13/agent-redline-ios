#if os(macOS)
import Foundation

/// The checkout the chat and the app share, or their Xcode project folder outside Git.
enum Worktree {
    static func root(of path: String) -> String {
        let files = FileManager.default
        let item = URL(filePath: path).standardizedFileURL
        var folder = item
        var isFolder: ObjCBool = false
        if !files.fileExists(atPath: folder.path, isDirectory: &isFolder) || !isFolder.boolValue
            || ["xcodeproj", "xcworkspace"].contains(folder.pathExtension)
        {
            folder = folder.deletingLastPathComponent()
        }
        var candidate = folder
        while candidate.path != "/" {
            if files.fileExists(atPath: candidate.appending(path: ".git").path) { return candidate.path }
            candidate = candidate.deletingLastPathComponent()
        }
        // A plain Xcode project often puts the app entry point in a subfolder. Only move a
        // source up to a project that builds it. Chat folders stay where the user opened them.
        guard item.pathExtension == "swift", item.path == item.resolvingSymlinksInPath().path,
            (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return folder.path }
        candidate = folder
        while candidate.path != "/" {
            let projects =
                (try? files.contentsOfDirectory(atPath: candidate.path))?.filter {
                    $0.hasSuffix(".xcodeproj")
                } ?? []
            if !projects.isEmpty {
                for name in projects {
                    if let project = try? SetupProjectFile(candidate.appending(component: name)),
                        project.buildsAppSource(item)
                    {
                        return candidate.path
                    }
                }
                break
            }
            candidate = candidate.deletingLastPathComponent()
        }
        return folder.path
    }
}

extension SetupProjectFile {
    /// Check target membership without opening any source files.
    fileprivate func buildsAppSource(_ source: URL) -> Bool {
        for target in objects.values
        where target["isa"] as? String == "PBXNativeTarget"
            && target["productType"] as? String == "com.apple.product-type.application"
        {
            for group in target["fileSystemSynchronizedGroups"] as? [String] ?? [] {
                guard objects[group]?["isa"] as? String == "PBXFileSystemSynchronizedRootGroup",
                    (objects[group]?["exceptions"] as? [String] ?? []).isEmpty,
                    let directory = pbx.path(of: group)?.standardizedFileURL,
                    directory.path.hasPrefix(root.path + "/")
                else { continue }
                if source.path.hasPrefix(directory.path + "/") { return true }
            }
            for phase in target["buildPhases"] as? [String] ?? []
            where objects[phase]?["isa"] as? String == "PBXSourcesBuildPhase" {
                for build in objects[phase]?["files"] as? [String] ?? [] {
                    if let ref = objects[build]?["fileRef"] as? String,
                        pbx.path(of: ref)?.standardizedFileURL.path == source.path
                    {
                        return true
                    }
                }
            }
        }
        return false
    }
}
#endif
