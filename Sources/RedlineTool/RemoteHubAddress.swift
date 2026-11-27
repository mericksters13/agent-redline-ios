#if os(macOS)
import Darwin
import Foundation

/// The optional host the phone reaches through its private Tailscale connection.
enum RemoteHubAddress {
    struct Invalid: LocalizedError {
        var errorDescription: String? {
            "Enter a Tailscale IP or a full MagicDNS name ending in .ts.net."
        }
    }

    static func parse(_ text: String) throws -> String? {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.isEmpty { return nil }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4 {
            let octets = parts.compactMap { UInt8($0) }
            if octets.count == 4, octets[0] == 100, (64...127).contains(octets[1]) { return host }
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
            if bytes.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) { return host }
        }
        if parts.count >= 4, parts.suffix(2) == ["ts", "net"],
            parts.allSatisfy({ label in
                !label.isEmpty && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
            })
        { return host }
        throw Invalid()
    }
}
#endif
