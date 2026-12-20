#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct TaskSetupTests {
    private let folder = TemporaryFolder("TaskSetupTests")
    private var store: RunStore { RunStore(HubPaths(root: folder.url)) }
    private let phone = SimulatorProfile(type: "iPhone-16", runtime: "iOS-18-1")
    private let tablet = SimulatorProfile(type: "iPad-Air", runtime: "iOS-18-2")

    @Test func pausedSetupRemembersBothDevicesWithoutReservingThem() throws {
        let intent = SetupIntent(goal: .pair, primary: phone, companion: tablet)
        try store.saveIntent(intent)
        let paused = try store.read()
        #expect(paused.setupIntent == intent)
        #expect(paused.runs.isEmpty && paused.devices.isEmpty)
        let old = try JSONDecoder().decode(SetupIntent.self, from: Data(#"{"goal":"demo"}"#.utf8))
        #expect(old.primary == nil && old.companion == nil)
    }

    @Test func hintSelectsWorkButCannotAuthorizeIt() throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let hint = SetupIntent(goal: .report, project: folder.url.path)
        let path = folder.url.appending(component: "onboarding.json")
        try JSONEncoder().encode(hint).write(to: path)
        #expect(try store.takeSetupHint() == hint)
        #expect(try store.takeSetupHint() == nil)
        let ledger = try store.read()
        #expect(ledger.setupPending == true && ledger.setupIntent == hint)
        #expect(ledger.runs.isEmpty && ledger.devices.isEmpty)
        #expect(try store.sessions().links.isEmpty)
        try store.saveIntent(nil)
        let finished = try store.read()
        #expect(finished.setupIntent == nil && !store.needsWelcome(finished))
    }

    @Test func setupDoesNotLowerCustomLimitsOrRequireTracking() throws {
        var ledger = RunLedger()
        #expect(ledger.startingLimits(free: 130).minimumGB == 30)
        ledger.limits.minimumGB = 200
        #expect(ledger.startingLimits(free: 40) == ledger.limits)
        #expect(ledger.missingDevices([phone, phone]) == 2)
        ledger.devices.append(ManagedSimulator(id: UUID(), name: "Test", profile: phone))
        #expect(ledger.missingDevices([phone]) == 0)
        #expect(ledger.missingDevices([tablet, phone]) == 1)
        #expect(ledger.missingDevices([phone, phone]) == 1)
    }

    @Test func activeAndIsolatedDevicesAreNotOfferedAsFree() {
        var ledger = RunLedger()
        let device = ManagedSimulator(id: UUID(), name: "Test", profile: phone)
        ledger.devices = [device]
        let job = RunRequest(
            key: "test",
            session: "test",
            agent: "Redline",
            task: "sample",
            project: "",
            scheme: "Example",
            profile: phone
        )
        var run = SimulatorRun(request: job)
        run.device = device.id
        run.phase = .running
        ledger.runs = [run]
        #expect(ledger.missingDevices([phone]) == 1)
        ledger.limits.parallel = 1
        #expect(ledger.missingDevices([phone]) == 0)
        ledger.runs[0].phase = .isolated
        #expect(ledger.missingDevices([phone]) == 1)
        var reviewed = RunLedger()
        reviewed.setupLimitsReviewed = true
        #expect(reviewed.startingLimits(free: 200) == RunLimits())
    }

    @Test func setupRespectsMinimumOSAndDeviceFamilies() {
        #expect(phone.supportsApp(minimum: "18.1.0", phone: true, pad: false))
        #expect(!phone.supportsApp(minimum: "18.2", phone: true, pad: true))
        #expect(!phone.supportsApp(minimum: "18", phone: false, pad: true))
        #expect(tablet.supportsApp(minimum: "18.2", phone: false, pad: true))
        #expect(!tablet.supportsApp(minimum: "18.1", phone: true, pad: false))
    }

    @Test func staleLimitsAndInsufficientSlotsBlockDeviceCreation() async throws {
        let job = RunRequest(
            key: "test",
            session: "test",
            agent: "Redline",
            task: "test",
            project: "",
            scheme: "Example",
            profile: phone,
            companion: tablet
        )
        var changed = RunLimits()
        changed.parallel = 1
        await #expect(throws: RunProblem.self) {
            try await store.startSetupRun(job, original: changed, suggested: RunLimits())
        }
        await #expect(throws: RunProblem.self) {
            try await store.startSetupRun(job, original: RunLimits(), suggested: changed)
        }
        #expect(try store.read().devices.isEmpty)
    }

    @Test func demoIsASeparateWritableCopyOfThePackagedApp() throws {
        let root = folder.url.appending(component: "package")
        #expect(throws: RunProblem.self) { try store.copyDemo(from: root) }
        let project = root.appending(path: "Examples/RedlineDemo/RedlineDemo.xcodeproj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data().write(to: root.appending(component: "Package.swift"))
        let original = project.appending(component: "project.pbxproj")
        try Data("original".utf8).write(to: original)
        let copy = try store.copyDemo(from: root)
        try Data("changed".utf8).write(to: copy.appending(component: "project.pbxproj"))
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
    }
}
#endif
