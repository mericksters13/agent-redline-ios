#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RunLimitDraftTests {
    @Test func typedLimitsSaveTogetherAndKeepCleanupSettings() async throws {
        let folder = TemporaryFolder("RunLimitDraftTests")
        let store = RunStore(HubPaths(root: folder.url))
        let original = RunLimits(cleanReleased: true, cleanLowDisk: true, cleanScratch: true, routeTemporary: true)
        try store.change { $0.limits = original }
        var draft = RunLimitDraft(original)
        #expect(draft.applying(to: original) == original)
        draft.parallel.text = "3"
        draft.simlessBuilds.text = "5"
        draft.simlessHosts.text = "12"
        draft.minimumGB.text = " 75\n"
        draft.cpuPercent.text = "8"
        #expect(draft.applying(to: original) == nil)
        draft.cpuPercent.text += "7"
        let updated = try #require(draft.applying(to: original))
        #expect(try store.read().limits == original)
        try await store.saveSetupLimits(updated, replacing: original)
        let saved = try store.read().limits
        #expect(saved.parallel == 3 && saved.minimumGB == 75 && saved.cpuPercent == 87)
        #expect(saved.simlessBuilds == 5 && saved.simlessHosts == 12)
        #expect(saved.cleanReleased && saved.cleanLowDisk && saved.cleanScratch)
        #expect(saved.routeTemporary == true)
    }

    @Test func olderPoolsRetainTheirSettingsAndUseTheSimlessDefaults() throws {
        let original = RunLimits(parallel: 3, minimumGB: 73, cpuPercent: 65, cleanLowDisk: true, routeTemporary: true)
        let older = Data(
            """
            {"parallel":3,"minimumGB":73,"cpuPercent":65,"cleanReleased":false,
             "cleanLowDisk":true,"cleanScratch":false,"routeTemporary":true}
            """.utf8
        )
        let loaded = try HubPaths.decoder.decode(RunLimits.self, from: older)
        #expect(loaded == original)
        #expect(loaded.simlessBuilds == 2 && loaded.simlessHosts == 4)
    }

    @Test func invalidSimlessLimitsCannotBeSavedOrLoaded() throws {
        let original = RunLimits()
        for key in [\RunLimitDraft.simlessBuilds, \.simlessHosts] {
            var draft = RunLimitDraft(original)
            draft.parallel.text = "4"
            for text in ["", "1.1", "0", "33", "-1"] {
                draft[keyPath: key].text = text
                #expect(draft.applying(to: original) == nil)
            }
        }
        for invalid in [RunLimits(simlessBuilds: 0), RunLimits(simlessHosts: 33)] {
            let data = try HubPaths.encoder.encode(invalid)
            #expect(throws: RunProblem.self) { try HubPaths.decoder.decode(RunLimits.self, from: data) }
        }
    }

    @Test func invalidTextCannotCommitEvenWhenAnotherFieldIsValid() {
        let original = RunLimits()
        var draft = RunLimitDraft(original)
        draft.parallel.text = "4"
        for text in ["", " ", "0", "-2", "+10", "1.5", "1 0", "4GB", "1001", String(repeating: "9", count: 50)] {
            draft.minimumGB.text = text
            #expect(draft.applying(to: original) == nil)
        }
    }

    @Test func exactBoundsAreValidAndArrowsStayInsideThem() {
        let draft = RunLimitDraft(RunLimits())
        for (var field, lower, upper) in [
            (draft.parallel, 1, 4), (draft.minimumGB, 1, 1000), (draft.cpuPercent, 10, 100),
            (draft.simlessBuilds, 1, 32), (draft.simlessHosts, 1, 32),
        ] {
            field.text = String(lower - 1)
            #expect(field.value == nil)
            field.text = String(lower)
            field.adjust(by: -1)
            #expect(field.value == lower)
            field.text = String(upper)
            field.adjust(by: 1)
            #expect(field.value == upper)
            field.text = String(upper + 1)
            #expect(field.value == nil)
        }
    }

    @Test func arrowsStartAtTheTypedValue() {
        var draft = RunLimitDraft(RunLimits())
        draft.minimumGB.text = "75"
        draft.minimumGB.adjust(by: 1)
        #expect(draft.minimumGB.text == "76")
        draft.cpuPercent.text = "87"
        draft.cpuPercent.adjust(by: -5)
        #expect(draft.cpuPercent.text == "82")
        draft.cpuPercent.text = "98"
        draft.cpuPercent.adjust(by: 5)
        #expect(draft.cpuPercent.text == "100")
        draft.cpuPercent.text = "12"
        draft.cpuPercent.adjust(by: -5)
        #expect(draft.cpuPercent.text == "10")
    }
}
#endif
