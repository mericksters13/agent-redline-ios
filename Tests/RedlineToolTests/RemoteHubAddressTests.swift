#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RemoteHubAddressTests {
    @Test func acceptsOnlyTailscaleAddresses() throws {
        #expect(try RemoteHubAddress.parse(" 100.101.2.3 ") == "100.101.2.3")
        #expect(try RemoteHubAddress.parse("FD7A:115C:A1E0::1") == "fd7a:115c:a1e0::1")
        #expect(try RemoteHubAddress.parse("Mac.Tailnet.TS.NET") == "mac.tailnet.ts.net")
        #expect(try RemoteHubAddress.parse("  ") == nil)
        for text in ["8.8.8.8", "100.128.0.1", "fd7b::1", "example.com", "mac.ts.net",
                     "https://mac.tailnet.ts.net", "mac.tailnet.ts.net:47361", "bad_.tailnet.ts.net"] {
            #expect(throws: RemoteHubAddress.Invalid.self) { try RemoteHubAddress.parse(text) }
        }
    }

    @Test func settingPersistsAcrossHubRestartsAndCanBeRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RemoteHubAddressTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HubPaths(root: root)
        func hub() -> Hub {
            Hub(paths: paths, devicectl: Devicectl(executable: URL(filePath: "/usr/bin/true")),
                apps: [], claudeChats: { [] })
        }
        let first = hub()
        #expect(first.remoteHost == nil)
        #expect(try first.setRemoteHost("Mac.Tailnet.TS.NET") == "mac.tailnet.ts.net")
        #expect(hub().remoteHost == "mac.tailnet.ts.net")
        #expect(throws: RemoteHubAddress.Invalid.self) { try first.setRemoteHost("example.com") }
        #expect(first.remoteHost == "mac.tailnet.ts.net")
        #expect(try first.setRemoteHost("") == nil)
        #expect(hub().remoteHost == nil)
    }
}
#endif
