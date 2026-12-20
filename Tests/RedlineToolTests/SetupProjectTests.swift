#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct SetupProjectTests {
    private let temporary = TemporaryFolder("SetupProjectTests")
    private var root: URL { temporary.url.resolvingSymlinksInPath() }
    private var project: URL { root.appending(path: "Plain.xcodeproj") }
    private var pbx: URL { project.appending(path: "project.pbxproj") }
    private var source: URL { root.appending(path: "Plain/App.swift") }
    private var kit: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var local: URL { root.appending(path: "Redline") }

    private let app = """
        import SwiftUI

        @main
        struct PlainApp: App {
            var body: some Scene {
                WindowGroup {
                    Text("Hello")
                }
            }
        }
        """

    private let document = """
        // !$*UTF8*$!
        {
        \tobjects = {
        \t\tROOT /* Project object */ = {
        \t\t\tisa = PBXProject;
        \t\t\ttargets = (TARGET, TESTS,);
        \t\t};
        \t\tTARGET /* Plain */ = {
        \t\t\tisa = PBXNativeTarget;
        \t\t\tbuildPhases = (SOURCES, FRAMEWORKS,);
        \t\t\tbuildConfigurationList = LIST;
        \t\t\tname = Plain;
        \t\t\tproductType = "com.apple.product-type.application";
        \t\t};
        \t\tFRAMEWORKS = {
        \t\t\tisa = PBXFrameworksBuildPhase;
        \t\t\tfiles = (
        \t\t\t);
        \t\t};
        \t\tSOURCES = { isa = PBXSourcesBuildPhase; files = (APPFILE,); };
        \t\tAPPFILE = { isa = PBXBuildFile; fileRef = APP; };
        \t\tAPP = { isa = PBXFileReference; path = "Plain/App.swift"; sourceTree = SOURCE_ROOT; };
        \t\tTESTS = { isa = PBXNativeTarget; name = Tests; buildConfigurationList = LIST; productType = "com.apple.product-type.bundle.unit-test"; };
        \t\tLIST = { isa = XCConfigurationList; buildConfigurations = (DEBUG,); };
        \t\tDEBUG = { isa = XCBuildConfiguration; name = Debug; buildSettings = {
        \t\t\tSDKROOT = iphoneos;
        \t\t\tIPHONEOS_DEPLOYMENT_TARGET = 18.0;
        \t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.plain;
        \t\t\tTARGETED_DEVICE_FAMILY = "1,2";
        \t\t}; };
        \t};
        \trootObject = ROOT;
        }
        """

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @discardableResult
    func fixture(_ metadata: String? = nil, text: String? = nil) throws -> SetupProject {
        try write(metadata ?? document, to: pbx)
        try write(text ?? app, to: source)
        return try #require(SetupProject.discover(in: project).first)
    }

    func nestedWorkspace() throws -> SetupProject {
        let workspace = root.appending(path: "Group.xcworkspace")
        try write(document, to: root.appending(path: "Mobile/Plain.xcodeproj/project.pbxproj"))
        try write(app, to: root.appending(path: "Mobile/Plain/App.swift"))
        try write(
            #"<Workspace><FileRef location="group:Mobile/Plain.xcodeproj"/></Workspace>"#,
            to: workspace.appending(path: "contents.xcworkspacedata")
        )
        return try #require(SetupProject.discover(in: workspace).first)
    }

    @Test func nestedWorkspaceBuildsThroughTheWorkspaceButMatchesReportsToTheApp() throws {
        let target = try nestedWorkspace()
        let folder = root.appending(path: "Mobile")
        let source = folder.appending(path: "Plain/App.swift")
        #expect(target.project.path == root.appending(path: "Group.xcworkspace").path)
        #expect(target.reportWorktree == folder.path)
        let chat = HubMessage.Chat(
            id: "test",
            agent: "codex",
            title: "Review",
            folder: "Mobile",
            isSameWorktree: true,
            lastActive: .now
        )
        let check = FirstReportCheck(
            worktree: target.reportWorktree,
            bundleID: target.bundleID,
            device: "device",
            chat: chat
        )
        let list = HubMessage.ChatList(agents: ["codex"], chats: [chat])
        #expect(check.suggestedChat(in: list, source: source.path) == chat.id)
        #expect(check.suggestedChat(in: list, source: target.project.path) == nil)
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: false)
        #expect(target.reportWorktree == root.path)
        #expect(target.reportWorktree == Worktree.root(of: source.path))
    }

    @Test func discoversOnlyApplicationsAndPrefersTheWorkspace() throws {
        let target = try fixture()
        #expect(target.name == "Plain")
        #expect(target.scheme == "Plain")
        #expect(target.bundleID == "com.example.plain")
        #expect(target.minimumOS == "18.0")
        #expect(target.supportsPhone && target.supportsPad && !target.supportsWatch)
        let workspace = root.appending(path: "Group.xcworkspace")
        try write(
            #"<Workspace><FileRef location="group:Plain.xcodeproj"/></Workspace>"#,
            to: workspace.appending(path: "contents.xcworkspacedata")
        )
        try write(
            #"<Scheme><BuildActionEntry buildForRunning="YES"><BuildableReference BlueprintIdentifier="TARGET"/></BuildActionEntry></Scheme>"#,
            to: workspace.appending(path: "xcshareddata/xcschemes/Run App.xcscheme")
        )
        let apps = try SetupProject.discover(in: root)
        #expect(apps.map(\.scheme) == ["Run App"])
        let choice = try #require(apps.first)
        #expect(choice.project.path == workspace.path)
        #expect(try choice.integration()?.changes.count == 2)
    }

    @Test func reviewApplyAndUndoPreserveUnrelatedTextAndSkipCompletedWork() throws {
        let target = try fixture()
        let edit = try #require(try target.integration())
        #expect(edit.preview.contains("Plain/App.swift"))
        #expect(edit.preview.contains(SetupProjectFile.repository))
        #expect(try Data(contentsOf: source) == Data(app.utf8))
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        try edit.apply()
        #expect(try String(contentsOf: source, encoding: .utf8).contains(#"Text("Hello").redline()"#))
        #expect(try String(contentsOf: pbx, encoding: .utf8).contains("/* Project object */"))
        #expect(try target.integration() == nil)
        #expect(throws: RunProblem.self) { try edit.apply() }
        try edit.undo()
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        #expect(try Data(contentsOf: source) == Data(app.utf8))
    }

    @Test func synchronizedGroupWithNoFrameworksBuildPhaseAndWatch() throws {
        let metadata = document.replacing("FRAMEWORKS,);", with: "WATCH,); fileSystemSynchronizedGroups = (GROUP,);")
            .replacing("files = (APPFILE,);", with: "files = ();")
            .replacing(
                "APPFILE = {",
                with: """
                    GROUP = { isa = PBXFileSystemSynchronizedRootGroup; path = Plain; };
                    WATCH = { isa = PBXCopyFilesBuildPhase; dstPath = "$(CONTENTS_FOLDER_PATH)/Watch"; files = (EXT,); };
                    APPFILE = {
                    """
            )
        let target = try fixture(metadata)
        #expect(target.supportsWatch)
        let edit = try #require(try target.integration())
        try edit.apply()
        #expect(try target.integration() == nil)
        try edit.undo()
        #expect(try Data(contentsOf: pbx) == Data(metadata.utf8))
    }

    @Test func changedFilesAreNeverOverwritten() throws {
        let edit = try #require(try fixture().integration())
        let revised = app + "\n// Keep this"
        try write(revised, to: source)
        #expect(throws: RunProblem.self) { try edit.apply() }
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        try write(app, to: source)
        try edit.apply()
        try write(revised, to: source)
        #expect(throws: RunProblem.self) { try edit.undo() }
        #expect(try Data(contentsOf: source) == Data(revised.utf8))
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
    }

    @Test func dirtyProjectRequiresReviewBeforeApplying() async throws {
        try await offPool { [self] in
            let target = try fixture()
            let edit = try #require(try target.integration())
            let result = CommandOutput.run(URL(filePath: "/usr/bin/git"), ["init", "--quiet"], directory: root)
            try #require(result != nil)
            #expect(throws: RunProblem.self) { _ = try target.integration() }
            #expect(throws: RunProblem.self) { try edit.apply() }
            #expect(try Data(contentsOf: pbx) == Data(document.utf8))
            #expect(try Data(contentsOf: source) == Data(app.utf8))
        }
    }

    @Test func localPackageUsesOnlyTheReviewedKitAndRelativePaths() throws {
        let target = try fixture()
        let plan = try #require(try target.integration(bundledKit: kit))
        #expect(plan.preview.contains("Redline/"))
        #expect(!FileManager.default.fileExists(atPath: local.path))
        try plan.apply()
        let projectText = try String(contentsOf: pbx, encoding: .utf8)
        #expect(projectText.contains("isa = XCLocalSwiftPackageReference; relativePath = Redline;"))
        #expect(!projectText.contains(kit.path))
        #expect(!projectText.contains(SetupProjectFile.repository))
        let entries = try FileManager.default.subpathsOfDirectory(atPath: local.path)
        #expect(
            entries.allSatisfy {
                ["Package.swift", "LICENSE", "Sources", "Sources/Redline"].contains($0)
                    || ($0.hasPrefix("Sources/Redline/") && $0.hasSuffix(".swift"))
            }
        )
        let package = try String(contentsOf: local.appending(path: "Package.swift"), encoding: .utf8)
        #expect(package.contains(#".define("REDLINE", .when(configuration: .debug))"#))
        #expect(!package.contains("RedlineTool"))
        for file in ["LICENSE", "Sources/Redline/Redline.swift", "Sources/Redline/HubLink.swift"] {
            #expect(try Data(contentsOf: local.appending(path: file)) == Data(contentsOf: kit.appending(path: file)))
        }
        #expect(try target.integration(bundledKit: kit) == nil)
        try FileManager.default.createDirectory(
            at: local.appending(path: ".swiftpm/xcode"),
            withIntermediateDirectories: true
        )
        try plan.undo()
        #expect(!FileManager.default.fileExists(atPath: local.path))
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        #expect(try Data(contentsOf: source) == Data(app.utf8))
    }

    @Test func localPackageRefusesCollisionsAndProtectsLaterEdits() throws {
        let target = try fixture()
        let plan = try #require(try target.integration(bundledKit: kit))
        let keep = local.appending(path: "Keep.swift")
        try write("Keep this", to: keep)
        #expect(throws: RunProblem.self) { _ = try target.integration(bundledKit: kit) }
        #expect(throws: RunProblem.self) { try plan.apply() }
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        #expect(try Data(contentsOf: keep) == Data("Keep this".utf8))
        try FileManager.default.moveItem(at: local, to: root.appending(path: "Another"))
        try plan.apply()
        let applied = try Data(contentsOf: pbx)
        try write("user edits", to: local.appending(path: "Package.swift"))
        #expect(throws: RunProblem.self) { try plan.undo() }
        #expect(try Data(contentsOf: pbx) == applied)
        #expect(try Data(contentsOf: local.appending(path: "Package.swift")) == Data("user edits".utf8))
    }

    @Test func phoneReportsRequireTheSameDeviceBundle() throws {
        let common = try fixture()
        #expect(common.supportsPhoneReports)
        let metadata = document.replacing(
            "SDKROOT = iphoneos;",
            with: #"SDKROOT = iphoneos; "PRODUCT_BUNDLE_IDENTIFIER[sdk=iphoneos*]" = com.example.device;"#
        )
        let split = try fixture(metadata)
        #expect(split.bundleID == common.bundleID)
        #expect(split.phoneBundleID == "com.example.device")
        #expect(!split.supportsPhoneReports)
    }

    @Test func anOlderKitIsNotSilentlyReplaced() throws {
        let target = try fixture()
        let edit = try #require(try target.integration())
        try edit.apply()
        let original = try String(contentsOf: pbx, encoding: .utf8)
        let older = original.replacing("minimumVersion = \(Update.version)", with: "minimumVersion = 0.1.0")
        try write(older, to: pbx)
        #expect(throws: RunProblem.self) { _ = try target.integration() }
        #expect(try Data(contentsOf: pbx) == Data(older.utf8))
        let resolution = project.appending(path: "project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        try write(
            #"{"pins":[{"location":"\#(SetupProjectFile.repository)","state":{"version":"\#(Update.version)"}}]}"#,
            to: resolution
        )
        #expect(try target.integration() == nil)
    }

    @Test func refusesUnsafeChanges() throws {
        let older = try fixture(document.replacing("18.0", with: "17.4"))
        #expect(throws: RunProblem.self) { _ = try older.integration() }
        let oldRelease = document.replacing("(DEBUG,);", with: "(DEBUG, RELEASE,);")
            .replacing(
                "DEBUG = {",
                with: """
                    RELEASE = { isa = XCBuildConfiguration; name = Release; buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 17.5; }; };
                    DEBUG = {
                    """
            )
        let mixed = try fixture(oldRelease)
        #expect(mixed.minimumOS == "18.0")
        #expect(throws: RunProblem.self) { _ = try mixed.integration() }
        #expect(try Data(contentsOf: pbx) == Data(oldRelease.utf8))
        let partial = try fixture(text: "import Redline\n" + app)
        #expect(throws: RunProblem.self) { _ = try partial.integration() }
        let custom = try fixture(text: app.replacing("WindowGroup", with: "MyWindowGroup"))
        #expect(throws: RunProblem.self) { _ = try custom.integration() }
        let example = try fixture(text: app.replacing("var body", with: "// var body"))
        #expect(throws: RunProblem.self) { _ = try example.integration() }
        let shared = try fixture(document.replacing("name = Tests;", with: "name = Tests; buildPhases = (SOURCES,);"))
        #expect(throws: RunProblem.self) { _ = try shared.integration() }
        let linked = try fixture()
        let alternate = root.appending(path: "Other.swift")
        try FileManager.default.moveItem(at: source, to: alternate)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: alternate)
        #expect(throws: RunProblem.self) { _ = try linked.integration() }
        #expect(try Data(contentsOf: pbx) == Data(document.utf8))
        #expect(try Data(contentsOf: alternate) == Data(app.utf8))
    }

    @Test func keepsXcodeGenSourceInSyncWhenInstalled() async throws {
        try await offPool { [self] in
            let target = try fixture()
            let spec = root.appending(path: "project.yml")
            let yaml = """
                name: Plain
                targets:
                  Plain:
                    type: application
                    platform: iOS
                    sources:
                      - Plain
                """
            try write(yaml, to: spec)
            guard
                ["/opt/homebrew/bin/xcodegen", "/usr/local/bin/xcodegen"].contains(where: {
                    FileManager.default.isExecutableFile(atPath: $0)
                })
            else {
                #expect(throws: RunProblem.self) { _ = try target.integration() }
                return
            }
            let edit = try #require(try target.integration())
            #expect(edit.changes.count == 3)
            try edit.apply()
            #expect(try String(contentsOf: spec, encoding: .utf8).contains("product: Redline"))
            try edit.undo()
            #expect(try Data(contentsOf: spec) == Data(yaml.utf8))
            let copy = try #require(try target.integration(bundledKit: kit))
            try copy.apply()
            #expect(try String(contentsOf: spec, encoding: .utf8).contains("path: Redline"))
            try copy.undo()
            try write(yaml.replacing("- Plain", with: "- ."), to: spec)
            #expect(throws: RunProblem.self) { _ = try target.integration(bundledKit: kit) }
        }
    }
}
#endif
