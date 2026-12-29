import Foundation

/// Whether a server's address may be sent a token. Over `https`, any. Over
/// plain `http`, where whoever carries the traffic reads it, only one that
/// stays in the house: this machine, a private address, Tailscale's, or a name
/// without a dot (`Design/SERVER_ACCOUNTS.md` §3).
///
/// Judged by the address as it is written, with no lookup. A spelling that
/// another part of the system may read as another address is refused.
public enum TokenTransport {
    public static let refusal = """
        over http:// the token is sent only to a local network's address, a Tailscale address (100.x.y.z) or a short \
        name such as bserver, not to a name with a dot: use https://, the short name or the IP address
        """

    public static func allows(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host?.isEmpty == false
        case "http": break
        default: return false
        }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              let host = parts.encodedHost?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") { return isHome(ipv6: String(host.dropFirst().dropLast())) }
        if host.contains(":") { return isHome(ipv6: host) }
        if host.contains(".") { return ipv4(host).map(isHome(ipv4:)) ?? false }
        return isShortName(host)
    }

    /// Four decimal numbers and nothing else: `127.1` and `0177.0.0.1` are read
    /// one way here and another there.
    private static func ipv4(_ text: String) -> [UInt8]? {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4 else { return nil }
        let bytes = pieces.compactMap { piece -> UInt8? in
            guard let byte = UInt8(piece), String(byte) == piece else { return nil }
            return byte
        }
        return bytes.count == 4 ? bytes : nil
    }

    private static func isHome(ipv4 bytes: [UInt8]) -> Bool {
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _), (192, 168), (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }

    /// `::1`, the private range `fc00::/7`, which holds Tailscale's
    /// `fd7a:115c:a1e0::/48`, and an IPv4 address written as `::ffff:…`.
    private static func isHome(ipv6 text: String) -> Bool {
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &address) { [UInt8]($0) }
        if bytes[0] & 0xFE == 0xFC { return true }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF { return isHome(ipv4: Array(bytes[12...])) }
        return bytes == [UInt8](repeating: 0, count: 15) + [1]
    }

    /// A name, not a number: `2130706433` and `0x7f000001` are addresses.
    private static func isShortName(_ host: String) -> Bool {
        let letters = UInt8(ascii: "a")...UInt8(ascii: "z"), digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard host.utf8.allSatisfy({ letters.contains($0) || digits.contains($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }) else {
            return false
        }
        if host.hasPrefix("0x"), host.dropFirst(2).allSatisfy(\.isHexDigit) { return false }
        return host.utf8.contains { letters.contains($0) }
    }
}
