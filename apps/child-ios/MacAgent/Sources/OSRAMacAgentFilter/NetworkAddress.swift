import Foundation

/// Which addresses are this Mac or the network it is on, rather than the internet.
public enum NetworkAddress {
    /// Loopback, private (RFC 1918, fc00::/7), link-local and multicast addresses. A name, or anything that is
    /// not an address, is not local.
    public static func isLocal(_ address: String) -> Bool {
        // `fe80::1%en0`: the part after % names the network interface.
        let text = String(address.prefix { $0 != "%" })
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return isLocalV4(withUnsafeBytes(of: &v4) { Array($0) })
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        // An IPv4 address written as IPv6: ::ffff:192.168.1.1
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return isLocalV4(Array(bytes[12...]))
        }
        let loopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        return loopback || bytes[0] & 0xFE == 0xFC || bytes[0] == 0xFF || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
    }

    private static func isLocalV4(_ bytes: [UInt8]) -> Bool {
        switch (bytes[0], bytes[1]) {
        case (10, _), (127, _), (169, 254), (192, 168), (172, 16...31), (224...239, _): return true
        default: return bytes == [255, 255, 255, 255]
        }
    }
}
