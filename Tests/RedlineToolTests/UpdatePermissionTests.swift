#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct UpdatePermissionTests {
    /// Claude Code settings with the person's own rules and hooks.
    private let settings: [String: Any] = [
        "permissions": ["allow": ["Bash(npm test)"], "deny": ["Bash(rm *)"]],
        "hooks": ["Stop": [["hooks": [["type": "command", "command": "node hook.mjs"]]]]],
    ]

    @Test func addsOnlyItsRuleAndRemovesItCleanly() {
        #expect(!UpdatePermission.isAllowed(in: settings))
        let added = UpdatePermission.adding(to: settings)
        #expect(UpdatePermission.isAllowed(in: added))
        let permissions = added["permissions"] as? [String: Any]
        #expect(permissions?["allow"] as? [String] == ["Bash(npm test)", "Bash(redline update)"])
        #expect(permissions?["deny"] as? [String] == ["Bash(rm *)"])
        #expect(
            NSDictionary(dictionary: added["hooks"] as? [String: Any] ?? [:]).isEqual(
                to: settings["hooks"] as! [String: Any]
            )
        )
        // Adding twice changes nothing.
        #expect(NSDictionary(dictionary: UpdatePermission.adding(to: added)).isEqual(to: added))
        #expect(NSDictionary(dictionary: UpdatePermission.removing(from: added)).isEqual(to: settings))
    }

    @Test func leavesNoEmptyPermissionsBehind() {
        let added = UpdatePermission.adding(to: [:])
        #expect((added["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(redline update)"])
        #expect(UpdatePermission.removing(from: added).isEmpty)
        // Nothing of Redline's to remove: the settings stay as they are.
        #expect(NSDictionary(dictionary: UpdatePermission.removing(from: settings)).isEqual(to: settings))
    }

    @Test func usesClaudeCodesConfigFolderWhenItIsSet() {
        #expect(
            UpdatePermission.settingsFile(in: [
                "HOME": "/Users/someone", "CLAUDE_CONFIG_DIR": "/Users/someone/work-claude",
            ])
            .path == "/Users/someone/work-claude/settings.json"
        )
        #expect(
            UpdatePermission.settingsFile(in: ["HOME": "/Users/someone"]).path == "/Users/someone/.claude/settings.json"
        )
    }
}
#endif
