#if os(macOS)
import Foundation
import Testing
@testable import RedlineTool

struct RemoteHubAddressTests {
    private func address(_ interface: String, _ address: String) -> RemoteHubAddress.InterfaceAddress {
        RemoteHubAddress.InterfaceAddress(interface: interface, address: address)
    }

    @Test func theTailscaleAddressIsFoundWithNothingEntered() {
        // As a Mac with Tailscale connected lists its tunnels: the system's own first.
        let connected = [
            address("utun0", "fe80::1%utun0"),
            address("utun4", "100.101.2.3"),
            address("utun4", "fd7a:115c:a1e0::1"),
            address("utun4", "fe80::2%utun4"),
        ]
        #expect(RemoteHubAddress.tailscale(among: connected) == "100.101.2.3")
        // A tailnet with IPv4 turned off still has its IPv6 address.
        #expect(RemoteHubAddress.tailscale(among: [address("utun4", "fd7a:115c:a1e0::1")]) == "fd7a:115c:a1e0::1")
    }

    @Test func withoutTailscaleThereIsNoAddress() {
        #expect(RemoteHubAddress.tailscale(among: []) == nil)
        #expect(RemoteHubAddress.tailscale(among: [address("utun0", "fe80::1%utun0")]) == nil)
        // Another VPN, or a carrier, in the range Tailscale also uses: not proof of Tailscale.
        #expect(RemoteHubAddress.tailscale(among: [address("utun2", "100.64.0.9")]) == nil)
        // Tailscale's ranges on something that isn't a tunnel.
        let ethernet = [address("en0", "100.101.2.3"), address("en0", "fd7a:115c:a1e0::1")]
        #expect(RemoteHubAddress.tailscale(among: ethernet) == nil)
        // Another VPN's address is never given for a Tailscale tunnel next to it.
        let both = [
            address("utun2", "100.64.0.9"), address("utun4", "fd7a:115c:a1e0::1"), address("utun4", "10.0.0.2"),
        ]
        #expect(RemoteHubAddress.tailscale(among: both) == "fd7a:115c:a1e0::1")
    }

    @Test func whatThisMacGivesIsATailscaleAddress() {
        // Reads this Mac's own interfaces: nil without Tailscale connected, as on a build machine.
        if let found = Hub.tailscaleAddress() { #expect(RemoteHubAddress.isTailscale(found)) }
    }

    @Test func onlyTailscaleRangesCount() {
        for host in ["100.64.0.1", "100.101.2.3", "100.127.255.254", "fd7a:115c:a1e0::1", "FD7A:115C:A1E0:AB12::9"] {
            #expect(RemoteHubAddress.isTailscale(host))
        }
        for host in ["100.63.255.255", "100.128.0.1", "192.168.1.2", "8.8.8.8", "fd7b::1", "fe80::1", "mac.local", ""] {
            #expect(!RemoteHubAddress.isTailscale(host))
        }
        // A connection's far end, as its bytes.
        #expect(RemoteHubAddress.isTailscale([100, 101, 2, 3]))
        #expect(!RemoteHubAddress.isTailscale([192, 168, 1, 2]))
        #expect(
            RemoteHubAddress.isTailscale([0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] + Array(repeating: 0, count: 9) + [1])
        )
        // An IPv4 address written as IPv6.
        let mapped: [UInt8] = Array(repeating: 0, count: 10) + [0xff, 0xff]
        #expect(RemoteHubAddress.isTailscale(mapped + [100, 101, 2, 3]))
        #expect(!RemoteHubAddress.isTailscale(mapped + [192, 168, 1, 2]))
        #expect(!RemoteHubAddress.isTailscale([100, 101, 2]))
    }
}
#endif
