#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

/// What the Tailscale setup window and the panel's row show for what the hub and Tailscale say.
struct TailscaleSetupTests {
    /// A `tailscale status --json` output with the given peers.
    private func status(_ state: String = "Running", peers: String) -> Data {
        Data(#"{"BackendState":"\#(state)","Self":{"OS":"macOS","Online":true},"Peer":\#(peers)}"#.utf8)
    }

    @Test func tailscalesStatusSaysWhetherAnIPhoneIsOnTheAccountAndOnline() {
        #expect(
            TailscaleSetup.phones(inStatus: status(peers: #"{"k1":{"OS":"iOS","Online":true,"HostName":"x"}}"#))
                == .online
        )
        #expect(
            TailscaleSetup.phones(
                inStatus: status(peers: #"{"k1":{"OS":"iOS","Online":false},"k2":{"OS":"linux","Online":true}}"#)
            ) == .offline
        )
        // Online counts when any of several iPhones is.
        #expect(
            TailscaleSetup.phones(
                inStatus: status(peers: #"{"k1":{"OS":"iOS","Online":false},"k2":{"OS":"iOS","Online":true}}"#)
            ) == .online
        )
        #expect(TailscaleSetup.phones(inStatus: status(peers: #"{"k1":{"OS":"windows","Online":true}}"#)) == .none)
        // An account with this Mac alone has no peers at all.
        #expect(TailscaleSetup.phones(inStatus: status(peers: "null")) == .none)
        #expect(TailscaleSetup.phones(inStatus: Data(#"{"BackendState":"Running"}"#.utf8)) == .none)
    }

    @Test func anythingUnexpectedInTailscalesStatusReadsAsUnknown() {
        // Tailscale says the format can change, so the hint never guesses.
        #expect(TailscaleSetup.phones(inStatus: status("NeedsLogin", peers: "null")) == .unknown)
        #expect(
            TailscaleSetup.phones(inStatus: status("Stopped", peers: #"{"k1":{"OS":"iOS","Online":true}}"#)) == .unknown
        )
        #expect(TailscaleSetup.phones(inStatus: status(peers: #"["not","peers"]"#)) == .unknown)
        #expect(TailscaleSetup.phones(inStatus: Data("not json".utf8)) == .unknown)
        #expect(TailscaleSetup.phones(inStatus: Data()) == .unknown)
    }

    @Test func theMacIsConnectedOnlyWithATailscaleAddress() {
        #expect(TailscaleSetup.Mac(isInstalled: false, address: nil) == .notInstalled)
        #expect(TailscaleSetup.Mac(isInstalled: true, address: nil) == .off)
        #expect(TailscaleSetup.Mac(isInstalled: true, address: "100.101.2.3") == .connected(address: "100.101.2.3"))
        // An App Store install Redline didn't find still counts once the address is there.
        #expect(TailscaleSetup.Mac(isInstalled: false, address: "100.101.2.3").isConnected)
    }

    @Test func aReportThatCameOverTailscaleCountsAsAPassUntilACheckSaysOtherwise() {
        let failed = TailscaleCheck(id: "c", result: .failed(.unreachable), at: .now)
        #expect(TailscaleSetup.PhoneStatus(check: nil, lastReportOverTailscale: false) == .notChecked)
        #expect(TailscaleSetup.PhoneStatus(check: nil, lastReportOverTailscale: true) == .reached)
        #expect(TailscaleSetup.PhoneStatus(check: failed, lastReportOverTailscale: true) == .failed(.unreachable))
        let checking = TailscaleCheck(id: "c", result: .checking, at: .now)
        #expect(TailscaleSetup.PhoneStatus(check: checking, lastReportOverTailscale: false) == .checking)
    }

    @Test func eachFailureNamesItsFix() {
        let phone = "Test iPhone"
        #expect(
            TailscaleSetup.fix(for: .unreachable, phone: phone, phones: .offline)
                .hasPrefix("Tailscale is off on Test iPhone.")
        )
        #expect(
            TailscaleSetup.fix(for: .unreachable, phone: phone, phones: .none)
                .contains("Sign in to Tailscale on Test iPhone with the same account")
        )
        #expect(
            TailscaleSetup.fix(for: .unreachable, phone: phone, phones: .unknown).hasPrefix(
                "Open Tailscale on Test iPhone."
            )
        )
        #expect(
            TailscaleSetup.fix(for: .noAnswer, phone: phone, phones: .online).contains("Update the Redline package")
        )
        #expect(TailscaleSetup.fix(for: .couldNotOpen, phone: phone, phones: .online).contains("Unlock it"))
        #expect(
            TailscaleSetup.fix(for: .noApp, phone: phone, phones: .online).contains("Run your app on it from Xcode")
        )
    }

    @Test func theRowSaysTheOneThingToDoNext() {
        #expect(TailscaleSetup.row(mac: .notInstalled, phones: []).action == .setUp)
        #expect(TailscaleSetup.row(mac: .off, phones: []).action == .openTailscale)
        let connected = TailscaleSetup.Mac.connected(address: "100.101.2.3")
        let first = TailscaleSetup.Phone(udid: "1", name: "First", status: .reached)
        var second = TailscaleSetup.Phone(udid: "2", name: "Second", status: .notChecked)

        var row = TailscaleSetup.row(mac: connected, phones: [first, second])
        #expect(row.action == .check(udid: "2"))
        #expect(row.actionTitle == "Check Second")

        second.status = .checking
        row = TailscaleSetup.row(mac: connected, phones: [first, second])
        #expect(row.action == nil)
        #expect(row.detail == "Checking Second")

        second.status = .failed(.unreachable)
        row = TailscaleSetup.row(mac: connected, phones: [first, second])
        #expect(row.action == .setUp)
        #expect(row.detail == "Second can't reach this Mac over Tailscale.")

        second.status = .reached
        row = TailscaleSetup.row(mac: connected, phones: [first, second])
        #expect(row.action == nil)
        #expect(row.detail == "Every iPhone reaches this Mac over Tailscale.")
        #expect(TailscaleSetup.row(mac: connected, phones: [first]).detail == "First reaches this Mac over Tailscale.")
        #expect(TailscaleSetup.row(mac: connected, phones: []).action == nil)
    }

    @Test func theQRCodeIsMadeOnThisMac() throws {
        let image = try #require(QRCode.image(for: TailscaleSetup.iOSAppStore, side: 112))
        #expect(image.size.width >= 100 && image.size.width <= 112)
        #expect(image.size.width == image.size.height)
    }
}
#endif
