#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct UpdateTests {
    @Test func comparesVersionsByNumber() {
        #expect(Update.isNewer("0.1.10", than: "0.1.9"))
        #expect(Update.isNewer("0.2", than: "0.1.9"))
        #expect(Update.isNewer("1.0.0", than: "0.9.99"))
        #expect(!Update.isNewer("0.1.9", than: "0.1.9"))
        #expect(!Update.isNewer("0.1", than: "0.1.0"))
        #expect(!Update.isNewer("0.1.8", than: "0.1.9"))
    }

    @Test func countsTheOlderOfTheCommandAndTheApp() {
        // An install that replaced the command but not the app still needs the update.
        #expect(Update.olderVersion("0.1.10", "0.1.9") == "0.1.9")
        #expect(Update.olderVersion("0.1.9", "0.1.10") == "0.1.9")
        #expect(Update.olderVersion("0.1.10", "0.1.10") == "0.1.10")
        #expect(Update.olderVersion("0.1.10", nil) == "0.1.10")
    }

    @Test func takesTheVersionFromAReleaseTag() {
        #expect(Update.version(inTag: "0.1.10") == "0.1.10")
        #expect(Update.version(inTag: "v0.2.0") == "0.2.0")
        // A tag that isn't a version is never installed.
        #expect(Update.version(inTag: "nightly") == nil)
        #expect(Update.version(inTag: "0.1.10-beta") == nil)
        #expect(Update.version(inTag: "0..1") == nil)
        #expect(Update.version(inTag: "-1.0") == nil)
    }

    @Test func readsTheLatestTagFromGitHub() {
        let json = Data(#"{"tag_name":"0.1.10","name":"0.1.10","draft":false}"#.utf8)
        #expect(Update.latestTag(inReleaseJSON: json) == "0.1.10")
        #expect(Update.latestTag(inReleaseJSON: Data(#"{"message":"Not Found"}"#.utf8)) == nil)
    }
}
#endif
