#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct WorktreeSetupTests {
    private let temporary = TemporaryFolder("WorktreeSetupTests")
    private var root: URL { temporary.url.resolvingSymlinksInPath() }

    @Test func plainProjectAndWorkspaceMatchTheAppSourceAndChat() throws {
        let sample = SetupProjectTests()
        defer { withExtendedLifetime(sample) {} }
        let app = try sample.fixture()
        let folder = app.project.deletingLastPathComponent()
        let source = folder.appending(path: "Plain/App.swift")
        let workspace = folder.appending(path: "Plain.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let chat = HubMessage.Chat(
            id: "test",
            agent: "codex",
            title: "Review",
            folder: folder.lastPathComponent,
            isSameWorktree: Worktree.root(of: source.path) == Worktree.root(of: folder.path),
            lastActive: .now
        )
        for container in [app.project, workspace] {
            let check = FirstReportCheck(
                worktree: Worktree.root(of: container.path),
                bundleID: app.bundleID,
                device: "device",
                chat: chat
            )
            let list = HubMessage.ChatList(agents: ["codex"], chats: [chat])
            #expect(check.suggestedChat(in: list, source: source.path) == chat.id)
        }
        let report = try fileInboxReport(
            "20261220-090000",
            bundleID: app.bundleID,
            in: HubPaths(root: root),
            listing: [
                "app": ["sourceFile": source.path], "firstReportTest": true,
                "destination": ["agent": chat.agent, "chat": chat.id],
            ]
        )
        let destination = Routing.destination(of: report, bundleID: app.bundleID) { _, _ in
            HubMessage.ChatList(agents: ["codex"], chats: [chat])
        }
        #expect(destination == .chat(.codex, id: chat.id))

        let unrelated = folder.appending(path: "Plain/Other.swift")
        try Data().write(to: unrelated)
        #expect(Worktree.root(of: unrelated.path) == unrelated.deletingLastPathComponent().path)
        #expect(Worktree.root(of: source.deletingLastPathComponent().path) != folder.path)
    }

    @Test func synchronizedSourcesStayInTheirOwnProjects() throws {
        let first = root.appending(path: "First")
        let second = root.appending(path: "Second")
        let one = try synchronizedApp(in: first)
        let two = try synchronizedApp(in: second)
        #expect(Worktree.root(of: one.path) == first.path)
        #expect(Worktree.root(of: two.path) == second.path)
        #expect(Worktree.root(of: one.path) != Worktree.root(of: two.path))

        let other = first.appending(path: "PlainExtra/App.swift")
        try FileManager.default.createDirectory(
            at: other.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: other)
        #expect(Worktree.root(of: other.path) == other.deletingLastPathComponent().path)

        let nested = try synchronizedApp(in: first.appending(path: "Plain/Nested"))
        #expect(Worktree.root(of: nested.path) == first.appending(path: "Plain/Nested").path)
    }

    @Test func gitDirectoryAndWorktreeFileTakePrecedence() throws {
        let folder = root.appending(path: "Project")
        let source = try synchronizedApp(in: folder)
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: false)
        #expect(Worktree.root(of: source.path) == root.path)
        let nested = folder.appending(path: "Plain")
        try Data("gitdir: ../worktrees/plain".utf8).write(to: nested.appending(path: ".git"))
        #expect(Worktree.root(of: source.path) == nested.path)
    }

    private func synchronizedApp(in folder: URL) throws -> URL {
        let project = folder.appending(path: "Plain.xcodeproj")
        let source = folder.appending(path: "Plain/Views/App.swift")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let document = """
            {
                rootObject = ROOT;
                objects = {
                    ROOT = { isa = PBXProject; targets = (APP,); };
                    APP = {
                        isa = PBXNativeTarget;
                        productType = "com.apple.product-type.application";
                        fileSystemSynchronizedGroups = (GROUP,);
                    };
                    GROUP = { isa = PBXFileSystemSynchronizedRootGroup; path = Plain; sourceTree = SOURCE_ROOT; };
                };
            }
            """
        try Data(document.utf8).write(to: project.appending(path: "project.pbxproj"))
        try Data().write(to: source)
        return source
    }
}
#endif
