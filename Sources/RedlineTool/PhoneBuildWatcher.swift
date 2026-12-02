#if os(macOS)
import CoreServices
import Foundation

/// Watches Xcode's build folder for apps built for iPhones, so the hub looks for a first install
/// on the paired phones soon after it, not at the next half-hourly discovery.
///
/// A phone says nothing when an app is installed on it, and a build without the hub's address
/// can't reach the hub. The Mac does see the build: Xcode writes the app to a `*-iphoneos`
/// products folder just before it installs it.
///
/// Thread safety: `stream` and `isStopped` are read and written only on `queue`. The event stream
/// holds this watcher unretained; the watcher lives as long as the hub, which is the whole
/// process.
final class PhoneBuildWatcher: @unchecked Sendable {
    private unowned let hub: Hub
    private let queue = DispatchQueue(label: "Redline.hub.builds", qos: .utility)
    private let roots: [String]
    private var stream: FSEventStreamRef?
    private var isStopped = false

    /// `roots` are Xcode's build folders; tests give folders of their own.
    init(hub: Hub, roots: [String] = PhoneBuildWatcher.derivedDataFolders()) {
        self.hub = hub
        self.roots = roots
    }

    /// Xcode's build folder, and the one set in Xcode's settings when it is another.
    static func derivedDataFolders() -> [String] {
        var folders = [
            AgentSettings.homeDirectory().appending(path: "Library/Developer/Xcode/DerivedData").path
        ]
        if let custom = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation"),
            custom.hasPrefix("/"), !folders.contains(custom)
        {
            folders.append(custom)
        }
        return folders
    }

    /// The app folder an iPhone build wrote, from a folder an event names.
    ///
    /// That is the `.app` folder right inside a `*-iphoneos` products folder, such as
    /// `.../Build/Products/Debug-iphoneos/Sample.app`, or a folder inside it. Nil for anything else,
    /// including the index builds Xcode makes for itself.
    static func builtApp(inChangedFolder path: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.contains("Index.noindex") else { return nil }
        for index in parts.indices.dropFirst()
        where parts[index].hasSuffix(".app") && parts[index - 1].hasSuffix("-iphoneos") {
            return URL(filePath: "/" + parts[...index].joined(separator: "/"), directoryHint: .isDirectory)
        }
        return nil
    }

    /// The bundle identifier in the Info.plist of the iOS app at `app`, or nil when there is none
    /// yet, such as while Xcode is still writing it.
    static func bundleID(ofAppAt app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appending(path: "Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    /// Starts watching.
    ///
    /// Folder-level events, since only the folders that changed are needed.
    func start() {
        queue.async { [self] in
            guard !isStopped, stream == nil else { return }
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
                guard let info else { return }
                let watcher = Unmanaged<PhoneBuildWatcher>.fromOpaque(info).takeUnretainedValue()
                let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
                // macOS dropped events or merged them into a folder: the paths don't name every change.
                let incomplete = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                        | kFSEventStreamEventFlagKernelDropped
                )
                let isIncomplete = (0..<count).contains { flags[$0] & incomplete != 0 }
                watcher.foldersDidChange(Array(changed.prefix(count)), isIncomplete: isIncomplete)
            }
            guard
                let stream = FSEventStreamCreate(
                    nil,
                    callback,
                    &context,
                    roots as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                    2,
                    FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
                )
            else {
                hub.log("Couldn't watch Xcode's build folder; new installs on iPhones are found at the next discovery")
                return
            }
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
            self.stream = stream
        }
    }

    func stop() {
        queue.sync {
            isStopped = true
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
            stream = nil
        }
    }

    /// Runs on `queue`, called by the event stream.
    ///
    /// When the events are `isIncomplete`, every watched app is looked for, since the build that
    /// changed can't be told.
    private func foldersDidChange(_ folders: [String], isIncomplete: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isStopped else { return }
        if isIncomplete {
            hub.appWasBuiltForPhones(nil)
            return
        }
        let apps = Set(folders.compactMap(Self.builtApp(inChangedFolder:)))
        for bundleID in Set(apps.compactMap(Self.bundleID(ofAppAt:))) {
            hub.appWasBuiltForPhones(bundleID)
        }
    }
}
#endif
