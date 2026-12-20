#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RunLimitDraftTests {
    @Test(arguments: [nil, false, true] as [Bool?])
    func typedLimitsSaveTogetherAndKeepCleanupSettings(_ routeTemporary: Bool?) async throws {
        let folder = TemporaryFolder("RunLimitDraftTests")
        let store = RunStore(HubPaths(root: folder.url))
        let original = RunLimits(
            cleanReleased: true,
            cleanLowDisk: true,
            cleanScratch: true,
            routeTemporary: routeTemporary
        )
        try store.change { $0.limits = original }
        var draft = RunLimitDraft(original)
        #expect(draft.applying(to: original) == original)
        draft.parallel.text = "3"
        draft.minimumGB.text = " 75\n"
        draft.cpuPercent.text = "8"
        #expect(draft.applying(to: original) == nil)
        draft.cpuPercent.text += "7"
        let updated = try #require(draft.applying(to: original))
        #expect(try store.read().limits == original)
        try await store.saveSetupLimits(updated, replacing: original)
        let saved = try store.read().limits
        #expect(saved.parallel == 3 && saved.minimumGB == 75 && saved.cpuPercent == 87)
        #expect(saved.cleanReleased && saved.cleanLowDisk && saved.cleanScratch)
        #expect(saved.routeTemporary == routeTemporary)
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
