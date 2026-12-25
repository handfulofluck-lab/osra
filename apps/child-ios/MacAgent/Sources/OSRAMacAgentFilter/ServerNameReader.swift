import Foundation

/// Reads the site's name out of the first bytes a connection sends: the server name in a TLS ClientHello
/// (RFC 6066 section 3), or the `Host` header of a plain HTTP request.
///
/// Roadmap 5.9, build step (iii), #988. macOS tells a content filter the name of a connection only when the app
/// used Apple's own networking to open it. For any other app the name has to be read here, or a rule written as
/// a name can never match. Foundation only, so every case is unit-tested without a signed process.
///
/// The input comes from whatever program the child runs, so nothing in it is trusted: every length is checked
/// before it is used, the total is capped, and a malformed message is "no name", never a crash. A crash here
/// would take the Mac's network filter down with it.
public enum ServerNameReader {
    public enum Result: Equatable {
        case name(String)
        /// What is here so far is a valid beginning; more bytes may complete it.
        case more
        /// Not TLS or HTTP, malformed, too long, or a message that carries no name.
        case none
    }

    /// The most this reads before it gives up. A ClientHello with post-quantum keys is about 2 KB, and web
    /// servers refuse request headers far below this size.
    public static let maximumBytes = 32 * 1024

    public static func read(_ data: Data) -> Result {
        let bytes = [UInt8](data.prefix(maximumBytes))
        guard let first = bytes.first else { return .more }
        let result = first == 0x16 ? readClientHello(bytes) : readHTTP(bytes)
        // At the cap, waiting for more would hold the connection for ever.
        if result == .more, bytes.count >= maximumBytes { return .none }
        return result
    }

    // MARK: - TLS

    static func readClientHello(_ bytes: [UInt8]) -> Result {
        // One handshake message may be split over several TLS records, so the records are joined first.
        var handshake: [UInt8] = []
        var position = 0
        while true {
            if let type = handshake.first, type != 0x01 { return .none }
            if handshake.count >= 4 {
                let length = Int(handshake[1]) << 16 | Int(handshake[2]) << 8 | Int(handshake[3])
                guard length <= maximumBytes else { return .none }
                if handshake.count >= 4 + length {
                    return serverName(inClientHello: Array(handshake[4..<(4 + length)]))
                }
            }
            if bytes.count > position, bytes[position] != 0x16 { return .none }
            if bytes.count > position + 1, bytes[position + 1] != 0x03 { return .none }
            guard bytes.count >= position + 5 else { return .more }
            let length = Int(bytes[position + 3]) << 8 | Int(bytes[position + 4])
            guard length > 0, length <= 16 * 1024 else { return .none }
            guard bytes.count >= position + 5 + length else { return .more }
            handshake += bytes[(position + 5)..<(position + 5 + length)]
            position += 5 + length
        }
    }

    private static func serverName(inClientHello body: [UInt8]) -> Result {
        var cursor = Cursor(body)
        guard cursor.skip(2 + 32),                                      // version, random
              let session = cursor.uint8(), cursor.skip(session),
              let ciphers = cursor.uint16(), cursor.skip(ciphers),
              let compression = cursor.uint8(), cursor.skip(compression),
              let extensionsLength = cursor.uint16(),
              let extensions = cursor.take(extensionsLength)
        else { return .none }

        var list = Cursor(extensions)
        while let type = list.uint16() {
            guard let length = list.uint16(), let content = list.take(length) else { return .none }
            guard type == 0 else { continue }
            var names = Cursor(content)
            guard names.uint16() != nil else { return .none }
            while let kind = names.uint8() {
                guard let length = names.uint16(), let value = names.take(length) else { return .none }
                if kind == 0 { return hostName(value) }
            }
            return .none
        }
        return .none
    }

    // MARK: - HTTP

    private static let methods = ["GET", "POST", "HEAD", "PUT", "OPTIONS", "DELETE", "PATCH", "CONNECT", "TRACE"]
        .map { Array("\($0) ".utf8) }

    static func readHTTP(_ bytes: [UInt8]) -> Result {
        // A few bytes are enough to rule out every other protocol, so nothing else is ever held back.
        let candidates = methods.filter { method in zip(method, bytes).allSatisfy { $0 == $1 } }
        guard !candidates.isEmpty else { return .none }
        guard candidates.contains(where: { bytes.count >= $0.count }) else { return .more }

        // Only complete lines: a `Host` cut in the middle would read as a different, shorter name.
        guard let lastNewline = bytes.lastIndex(of: 0x0A) else { return .more }
        let lines = bytes[..<lastNewline]
            .split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { $0.last == 0x0D ? $0.dropLast() : $0 }

        if let request = lines.first, request.starts(with: Array("CONNECT ".utf8)) {
            // To a proxy: the site is the request's target, `name:port`.
            let parts = request.split(separator: 0x20)
            return parts.count >= 2 ? hostName(withoutPort(Array(parts[1]))) : .none
        }
        for line in lines.dropFirst() {
            if line.isEmpty { return .none }
            guard let colon = line.firstIndex(of: 0x3A) else { continue }
            guard String(decoding: line[..<colon], as: UTF8.self).lowercased() == "host" else { continue }
            let value = String(decoding: line[line.index(after: colon)...], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            return hostName(withoutPort(Array(value.utf8)))
        }
        return .more
    }

    private static func withoutPort(_ value: [UInt8]) -> [UInt8] {
        guard value.first != UInt8(ascii: "[") else { return value }
        return Array(value.prefix { $0 != 0x3A })
    }

    // MARK: - Names

    /// Letters, digits, dots, hyphens and underscores, at most 253 characters, and not an address.
    private static func hostName(_ value: [UInt8]) -> Result {
        guard !value.isEmpty, value.count <= 254 else { return .none }
        let valid = value.allSatisfy { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F: return true
            default: return false
            }
        }
        guard valid else { return .none }
        let name = String(decoding: value, as: UTF8.self)
        return isAddress(name) ? .none : .name(name)
    }

    /// An IPv4 or IPv6 literal. An address is not a name: no rule can match it.
    public static func isAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
    }

    /// Bounds-checked reading: every step returns nil instead of running past the end.
    private struct Cursor {
        private let bytes: [UInt8]
        private var position = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func skip(_ count: Int) -> Bool { take(count) != nil }

        mutating func take(_ count: Int) -> [UInt8]? {
            guard count >= 0, bytes.count - position >= count else { return nil }
            defer { position += count }
            return Array(bytes[position..<(position + count)])
        }

        mutating func uint8() -> Int? { take(1).map { Int($0[0]) } }

        mutating func uint16() -> Int? { take(2).map { Int($0[0]) << 8 | Int($0[1]) } }
    }
}
