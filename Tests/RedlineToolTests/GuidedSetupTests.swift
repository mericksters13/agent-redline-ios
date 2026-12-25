#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct GuidedSetupTests {
    private let temporary = TemporaryFolder("GuidedSetup")
    private var paths: HubPaths { HubPaths(root: temporary.url) }
    private var store: RunStore { RunStore(paths) }
    private let phone = SimulatorProfile(type: "iPhone-17-Pro", runtime: "iOS-27-0")

    private func managed() -> ManagedSimulator {
        ManagedSimulator(id: UUID(), name: "Redline " + UUID().uuidString, profile: phone)
    }

    private func inventory(_ device: ManagedSimulator, state: String = "Shutdown") -> RunXcode.Inventory {
        let model = "com.apple.CoreSimulator.SimDeviceType." + phone.type
        let runtime = "com.apple.CoreSimulator.SimRuntime." + phone.runtime
        let installed = RunXcode.Inventory.Runtime(
            identifier: runtime,
            isAvailable: true,
            supportedDeviceTypes: [.init(identifier: model, productFamily: "iPhone")]
        )
        let sim = RunXcode.Inventory.Device(
            udid: device.id,
            name: device.name,
            deviceTypeIdentifier: model,
            dataPath: "/Devices/\(device.id.uuidString)/data",
            state: state,
            isAvailable: true
        )
        return RunXcode.Inventory(runtimes: [installed], devices: [runtime: [sim]], pairs: [:])
    }

    @Test @MainActor func completionRequiresEverySelectedAgent() {
        let ready = HubWindowModel.AgentRow(.claude, state: "Ready", health: .working)
        let broken = HubWindowModel.AgentRow(.codex, state: "Offline", health: .broken)
        #expect(GuidedSetup.resultTitle(agents: [ready, broken], reserved: true) == "Setup needs attention")
        #expect(GuidedSetup.resultTitle(agents: [ready], reserved: true) == "Ready with Claude Code")
        #expect(!GuidedSetup.accessReady([ready], selected: []))
        #expect(GuidedSetup.accessReady([ready], selected: [.claude]))
        #expect(!GuidedSetup.accessReady([ready], selected: [.codex]))
        #expect(!GuidedSetup.accessReady([ready, broken], selected: [.claude, .codex]))
        let codex = HubWindowModel.AgentRow(.codex, state: "Ready", health: .working)
        #expect(GuidedSetup.accessReady([ready, codex], selected: [.claude, .codex]))
        #expect(GuidedSetup.accessReady([codex], selected: [.codex]))
        #expect(!GuidedSetup.accessReady([codex], selected: [.codex, .claude]))
        #expect(GuidedSetup.resultTitle(agents: [ready], reserved: false) == "Setup needs attention")
        #expect(GuidedSetup.resultTitle(agents: [broken], reserved: true) == "Setup needs attention")
        #expect(GuidedSetup.resultTitle(agents: [], reserved: true) == "Setup needs attention")
    }

    @Test func welcomeOnlyForFirstVisit() async throws {
        let state = try store.read()
        #expect(store.needsWelcome(state))
        #expect(!store.needsWelcome(RunLedger(devices: [managed()])))
        #expect(!store.needsWelcome(RunLedger(limits: RunLimits(minimumGB: 55))))
        try await store.pauseSetup()
        let reopened = RunStore(paths)
        let saved = try reopened.read()
        #expect(!reopened.needsWelcome(saved))
        #expect(saved.setupPending == true)
        #expect(saved.setupDismissed != true)
        #expect(saved.limits == state.limits)
        #expect(saved.runs.isEmpty && saved.devices.isEmpty)
    }

    @Test func preferManagedThenNewerPhoneAndRuntime() {
        let older = SimulatorProfile(type: "iPhone-XS-Max", runtime: "iOS-18-2")
        let models = [phone, older, SimulatorProfile(type: "iPhone-9", runtime: phone.runtime)]
        var device = managed()
        device.profile = older
        #expect(SimulatorProfile.preferred(in: models, managed: []) == phone)
        #expect(SimulatorProfile.preferred(in: models, managed: [device]) == older)
        #expect(SimulatorProfile.preferred(in: [phone], managed: [device]) == phone)
        #expect(SimulatorProfile.preferred(in: [], managed: [device]) == nil)
    }

    @Test func backgroundAgentDiscoveryDoesNotSkipSetup() throws {
        try FileManager.default.createDirectory(at: paths.hub, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: ProjectHistory.fileURL(paths))
        #expect(store.needsWelcome(RunLedger()))
    }

    @Test func existingReportsBypassWelcome() throws {
        try FileManager.default.createDirectory(
            at: paths.inbox.appending(path: "app"),
            withIntermediateDirectories: true
        )
        #expect(!store.needsWelcome(RunLedger()))
    }

    @Test func suggestionsKeepFilePreferencesAndAdaptToCapacity() {
        let current = RunLimits(minimumGB: 91, cleanReleased: true, cleanLowDisk: true, cleanScratch: true)
        let small = current.suggested(memoryGB: 8, cores: 4, freeGB: 120)
        #expect(small.parallel == 1 && small.cpuPercent == 75)
        let medium = current.suggested(memoryGB: 16, cores: 8, freeGB: 70)
        #expect(medium.parallel == 2 && medium.minimumGB == 20)
        let large = current.suggested(memoryGB: 32, cores: 12, freeGB: 120)
        #expect(large.parallel == 3 && large.minimumGB == 30 && large.cpuPercent == 85)
        #expect(large.cleanReleased && large.cleanLowDisk && large.cleanScratch)
        #expect(current.minimumGB == 91)
        #expect(current.suggested(memoryGB: 64, cores: 12, freeGB: nil).parallel == 3)
        #expect(current.suggested(memoryGB: 16, cores: 8, freeGB: 1).parallel == 2)
    }

    @Test func limitsRejectConcurrentChanges() async throws {
        let existing = RunLimits()
        let custom = RunLimits(parallel: 1, minimumGB: 74)
        try await store.saveSetupLimits(custom, replacing: existing)
        await #expect(throws: RunProblem.self) { try await store.saveSetupLimits(existing, replacing: existing) }
        let final = try store.read()
        #expect(final.limits == custom)
    }

    @Test func checkReleasesReservationWithoutHistoryOrFiles() throws {
        let sim = managed()
        try store.change {
            $0.devices = [sim]
            $0.limits.minimumGB = Int.max
        }
        let original = try store.read()
        let reservation = try store.testReservation(phone, inventory: inventory(sim), cpu: 15, memory: false)
        #expect(reservation == sim)
        #expect(try store.read() == original)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
        #expect(Set(files) == ["pool.json", "pool.lock"])
    }

    @Test func checkRejectsUnavailableOrPersonalSimulators() throws {
        let sim = managed()
        let available = inventory(sim)
        #expect(throws: RunProblem.self) {
            try store.testReservation(phone, inventory: available, cpu: 10, memory: false)
        }
        try store.change { $0.devices = [sim] }
        let original = try store.read()
        for other in [inventory(managed()), inventory(sim, state: "Booted")] {
            #expect(throws: RunProblem.self) {
                try store.testReservation(phone, inventory: other, cpu: 10, memory: false)
            }
        }
        for (cpu, memory) in [(99, false), (4, true)] {
            #expect(throws: RunProblem.self) {
                try store.testReservation(phone, inventory: available, cpu: cpu, memory: memory)
            }
        }
        #expect(try store.read() == original)
    }

    @Test func checkNeverTakesAnAgentsReservation() throws {
        let sim = managed()
        let request = RunRequest(
            key: "work",
            session: "active",
            agent: "Test",
            task: "Test",
            project: "Demo.xcodeproj",
            scheme: "Demo",
            profile: phone
        )
        try store.change { ledger in
            ledger.devices = [sim]
            _ = try ledger.claim(request, pressure: nil)
        }
        let before = try store.read()
        #expect(throws: RunProblem.self) {
            try store.testReservation(phone, inventory: inventory(sim), cpu: 3, memory: false)
        }
        #expect(try store.read() == before)
    }
}
#endif
