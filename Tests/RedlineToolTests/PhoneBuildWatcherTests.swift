#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct PhoneBuildWatcherTests {
    private let temporary = TemporaryFolder("PhoneBuildWatcherTests")

    @Test func findsTheAppAnIPhoneBuildWrote() {
        let products = "/Users/someone/Library/Developer/Xcode/DerivedData/Sample-abc/Build/Products"
        #expect(
            PhoneBuildWatcher.builtApp(inChangedFolder: products + "/Debug-iphoneos/Sample.app")?.path
                == products + "/Debug-iphoneos/Sample.app"
        )
        // A folder inside the app, such as an extension's, names the app.
        #expect(
            PhoneBuildWatcher.builtApp(inChangedFolder: products + "/Debug-iphoneos/Sample.app/PlugIns/Widget.appex/")?
                .path
                == products + "/Debug-iphoneos/Sample.app"
        )
        // Not a simulator or Mac build, not the build's intermediate files, and not Xcode's index builds.
        #expect(PhoneBuildWatcher.builtApp(inChangedFolder: products + "/Debug-iphonesimulator/Sample.app") == nil)
        #expect(PhoneBuildWatcher.builtApp(inChangedFolder: products + "/Debug/Sample.app") == nil)
        #expect(PhoneBuildWatcher.builtApp(inChangedFolder: products + "/Debug-iphoneos") == nil)
        #expect(
            PhoneBuildWatcher.builtApp(
                inChangedFolder:
                    "/DerivedData/Sample-abc/Build/Intermediates.noindex/Sample.build/Debug-iphoneos/Sample.build"
            ) == nil
        )
        #expect(
            PhoneBuildWatcher.builtApp(
                inChangedFolder: "/DerivedData/Sample-abc/Index.noindex/Build/Products/Debug-iphoneos/Sample.app"
            ) == nil
        )
    }

    @Test func readsTheBuiltAppsBundleID() throws {
        let app = temporary.url.appending(path: "Debug-iphoneos/Sample.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        // Before Xcode writes the Info.plist, there is no bundle ID yet.
        #expect(PhoneBuildWatcher.bundleID(ofAppAt: app) == nil)
        // Xcode writes it as a binary property list.
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.sample"],
            format: .binary,
            options: 0
        )
        try info.write(to: app.appending(path: "Info.plist"))
        #expect(PhoneBuildWatcher.bundleID(ofAppAt: app) == "com.example.sample")
    }
}
#endif
