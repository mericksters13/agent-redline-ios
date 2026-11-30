#if os(macOS)
import Darwin
import Foundation

/// The Mac's Tailscale address, which a phone on the same tailnet reaches from any network.
///
/// The hub finds it among the Mac's own network interfaces, so there is nothing to enter.
enum RemoteHubAddress {
    /// One address of one network interface, as text.
    struct InterfaceAddress: Equatable, Sendable {
        var interface: String
        var address: String
    }

    /// The Mac's Tailscale IPv4 address, or its IPv6 address on a tailnet without IPv4.
    ///
    /// Tailscale's interface is the tunnel that holds an address in Tailscale's own IPv6 range.
    /// Other VPNs and carriers also use 100.64.0.0/10, so an IPv4 address there isn't proof alone.
    /// Nil while Tailscale isn't installed or isn't connected.
    static func tailscale(among addresses: [InterfaceAddress]) -> String? {
        let tunnels = Set(
            addresses.filter { $0.interface.hasPrefix("utun") && isTailscaleIPv6($0.address) }.map(\.interface)
        )
        // The lowest-numbered tunnel, so the answer doesn't change between looks.
        guard let tunnel = tunnels.min() else { return nil }
        let own = addresses.filter { $0.interface == tunnel && isTailscale($0.address) }.map(\.address)
        return own.first { !isTailscaleIPv6($0) } ?? own.first
    }

    /// Whether `host` is an address Tailscale gives a device: 100.64.0.0/10 or fd7a:115c:a1e0::/48.
    static func isTailscale(_ host: String) -> Bool {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 { return isTailscale(withUnsafeBytes(of: ipv4) { Array($0) }) }
        return isTailscaleIPv6(host)
    }

    /// `isTailscale` for an address's 4 or 16 bytes, such as a connection's far end.
    ///
    /// An IPv4 address written as IPv6 (::ffff:100.64.0.1) counts as the IPv4 address it is.
    static func isTailscale(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4:
            return bytes[0] == 100 && (64...127).contains(bytes[1])
        case 16:
            if bytes.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) { return true }
            let isMappedIPv4 = bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
            return isMappedIPv4 && isTailscale(Array(bytes.suffix(4)))
        default:
            return false
        }
    }

    private static func isTailscaleIPv6(_ host: String) -> Bool {
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, host, &ipv6) == 1 else { return false }
        return withUnsafeBytes(of: ipv6) { Array($0) }.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }
}
#endif
