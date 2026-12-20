#if os(macOS)
import Foundation

extension SetupProjectFile {
    /// Preserve comments and formatting in the project.
    ///
    /// Compare the whole graph to the intended changes before offering an edit.
    func addPackage(to target: String, name: String, local: Bool) throws -> SetupProjectEdit.Change {
        let issue = RunProblem("This project uses a custom format. Add the Redline package in Xcode.")
        guard var text = String(data: data, encoding: .utf8),
            var expected = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw issue }
        var graph = objects
        var additions = ""
        func object(_ fields: [String: Any], _ definition: String) -> String {
            let key = String(UUID().uuidString.replacing("-", with: "").prefix(24))
            graph[key] = fields
            additions += "\n\t\t\(key) /* Redline */ = { \(definition) };"
            return key
        }
        func prepend(_ entry: String, to key: String, in owner: String) throws {
            guard
                let start = text.range(
                    of: #"(?m)^\t\t"# + NSRegularExpression.escapedPattern(for: owner)
                        + #"(?: /\* .*? \*/)? = \{\r?\n"#,
                    options: .regularExpression
                ),
                let closing = text.range(
                    of: #"(?m)^\t\t\};"#,
                    options: .regularExpression,
                    range: start.upperBound..<text.endIndex
                )
            else { throw issue }
            let contents = start.upperBound..<closing.lowerBound
            let existing = graph[owner]?[key] as? [String] ?? []
            let item = "\n\t\t\t\t\(entry) /* Redline */,"
            if graph[owner]?[key] != nil {
                guard let list = text.range(of: "\t\t\t\(key) = (", range: contents) else { throw issue }
                text.insert(contentsOf: item, at: list.upperBound)
            } else {
                text.insert(contentsOf: "\t\t\t\(key) = (\(item)\n\t\t\t);\n", at: closing.lowerBound)
            }
            graph[owner]?[key] = [entry] + existing
        }

        let package: String
        if local {
            package = object(
                ["isa": "XCLocalSwiftPackageReference", "relativePath": "Redline"],
                "isa = XCLocalSwiftPackageReference; relativePath = Redline;"
            )
        } else {
            package = object(
                [
                    "isa": "XCRemoteSwiftPackageReference", "repositoryURL": Self.repository,
                    "requirement": ["kind": "upToNextMinorVersion", "minimumVersion": Update.version],
                ],
                """
                isa = XCRemoteSwiftPackageReference; repositoryURL = "\(Self.repository)"; requirement = { kind = upToNextMinorVersion; minimumVersion = \(Update.version); };
                """
            )
        }
        let product = object(
            ["isa": "XCSwiftPackageProductDependency", "package": package, "productName": "Redline"],
            "isa = XCSwiftPackageProductDependency; package = \(package); productName = Redline;"
        )
        let build = object(
            ["isa": "PBXBuildFile", "productRef": product],
            "isa = PBXBuildFile; productRef = \(product);"
        )
        try prepend(package, to: "packageReferences", in: rootID)
        try prepend(product, to: "packageProductDependencies", in: target)
        let frameworks = (objects[target]?["buildPhases"] as? [String] ?? []).filter {
            objects[$0]?["isa"] as? String == "PBXFrameworksBuildPhase"
        }
        if let first = frameworks.first {
            guard frameworks.count == 1,
                !objects.contains(where: { key, value in
                    key != target && (value["buildPhases"] as? [String] ?? []).contains(first)
                })
            else { throw issue }
            try prepend(build, to: "files", in: first)
        } else {
            let phase = object(
                [
                    "isa": "PBXFrameworksBuildPhase", "buildActionMask": "2147483647", "files": [build],
                    "runOnlyForDeploymentPostprocessing": "0",
                ],
                "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (\(build),); runOnlyForDeploymentPostprocessing = 0;"
            )
            try prepend(phase, to: "buildPhases", in: target)
        }
        guard let header = text.range(of: "\tobjects = {") else { throw issue }
        text.insert(contentsOf: additions, at: header.upperBound)
        let after = Data(text.utf8)
        expected["objects"] = graph
        guard let parsed = try PropertyListSerialization.propertyList(from: after, format: nil) as? NSDictionary,
            parsed.isEqual(to: expected)
        else { throw issue }
        return .init(
            file: file,
            before: data,
            after: after,
            description: local
                ? "Link \(name) to the local Redline package beside the project."
                : "Link Redline \(Update.version) to \(name). Allow patch updates from \(Self.repository)."
        )
    }

    /// For straightforward XcodeGen projects, keep the spec in sync with the project.
    ///
    /// Check both documents through XcodeGen without running its generation scripts.
    func updateSpec(target: String, kit: SetupProjectKit?) throws -> SetupProjectEdit.Change? {
        let fm = FileManager.default
        let specs = ["project.yml", "project.yaml"].map { root.appending(component: $0) }.filter {
            fm.fileExists(atPath: $0.path)
        }
        guard let spec = specs.first else { return nil }
        let issue = RunProblem("This project needs XcodeGen review. Add Redline to its app target in the project spec.")
        let before = try Self.read(spec)
        guard specs.count == 1, let text = String(data: before, encoding: .utf8),
            !text.contains("include:"), !text.contains("Redline"), !text.contains(Update.repository),
            let executable = ["/opt/homebrew/bin/xcodegen", "/usr/local/bin/xcodegen"].first(where: {
                fm.isExecutableFile(atPath: $0)
            })
        else { throw issue }
        func document(_ url: URL) throws -> [String: Any] {
            guard
                let output = CommandOutput.run(
                    URL(filePath: executable),
                    ["dump", "--type", "json", "--no-env", "--spec", url.path],
                    maximumBytes: 2_097_152
                ), let doc = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
            else { throw issue }
            return doc
        }
        var expected = try document(spec)
        guard expected["name"] as? String == project.deletingPathExtension().lastPathComponent,
            var targets = expected["targets"] as? [String: [String: Any]], var app = targets[target],
            app["type"] as? String == "application", app["platform"] as? String == "iOS"
        else { throw issue }
        var packages = expected["packages"] as? [String: Any] ?? [:]
        let package: String
        if let kit {
            for item in targets.values {
                guard let sources = item["sources"] as? [Any] else { throw issue }
                for source in sources {
                    guard let path = source as? String ?? (source as? [String: Any])?["path"] as? String,
                        !path.contains("*"), !path.contains("$"), !path.isEmpty,
                        kit.separate(from: root.appending(path: path))
                    else { throw issue }
                }
            }
            packages["Redline"] = ["path": "Redline"]
            package = "  Redline:\n    path: Redline"
        } else {
            packages["Redline"] = ["url": Self.repository, "minorVersion": Update.version]
            package = "  Redline:\n    url: \(Self.repository)\n    minorVersion: \"\(Update.version)\""
        }
        expected["packages"] = packages
        app["dependencies"] = [["package": "Redline", "product": "Redline"]] + (app["dependencies"] as? [Any] ?? [])
        targets[target] = app
        expected["targets"] = targets

        var lines = text.components(separatedBy: "\n")
        guard let index = lines.firstIndex(of: "  \(target):") else { throw issue }
        let block = lines.indices.dropFirst(index + 1).prefix { lines[$0].hasPrefix("    ") || lines[$0].isEmpty }
        let dependency = "      - package: Redline\n        product: Redline"
        if let existing = block.first(where: { lines[$0] == "    dependencies:" }) {
            lines.insert(dependency, at: existing + 1)
        } else {
            lines.insert("    dependencies:\n" + dependency, at: index + 1)
        }
        if let existing = lines.firstIndex(of: "packages:") {
            lines.insert(package, at: existing + 1)
        } else {
            lines.append("packages:\n" + package + "\n")
        }
        let result = Data(lines.joined(separator: "\n").utf8)
        let temp = fm.temporaryDirectory.appending(component: UUID().uuidString + ".yml")
        try result.write(to: temp, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: temp) }
        guard try NSDictionary(dictionary: document(temp)).isEqual(to: expected) else { throw issue }
        return .init(
            file: spec,
            before: before,
            after: result,
            description: "Keep the same dependency in the XcodeGen app target."
        )
    }
}
#endif
