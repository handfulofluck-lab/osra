import XCTest
@testable import OSRAMacAgentFilter

/// Reading a site's name from a connection's first bytes. The bytes come from any program on the Mac, so half of
/// these are about what must NOT happen. Each names the mutant it kills.
final class ServerNameReaderTests: XCTestCase {

    // MARK: - Builders

    static func uint16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }

    static func serverNameExtension(_ host: String) -> [UInt8] {
        let name: [UInt8] = [0x00] + uint16(host.utf8.count) + Array(host.utf8)
        return uint16(0) + uint16(name.count + 2) + uint16(name.count) + name
    }

    /// The ClientHello handshake message, without its TLS record.
    static func hello(extensions: [UInt8]) -> [UInt8] {
        var body: [UInt8] = [0x03, 0x03] + [UInt8](repeating: 0xAB, count: 32)
        body += [32] + [UInt8](repeating: 0xCD, count: 32)
        body += uint16(4) + [0x13, 0x01, 0x13, 0x02]
        body += [1, 0]
        body += uint16(extensions.count) + extensions
        return [0x01, 0x00] + uint16(body.count) + body
    }

    static func record(_ payload: [UInt8]) -> [UInt8] { [0x16, 0x03, 0x01] + uint16(payload.count) + payload }

    static func clientHello(_ host: String, before: [UInt8] = []) -> Data {
        Data(record(hello(extensions: before + serverNameExtension(host))))
    }

    private func http(_ text: String) -> ServerNameReader.Result { ServerNameReader.read(Data(text.utf8)) }

    // MARK: - TLS

    // Mutant: a wrong offset for the session id, ciphers or extensions, so no browser's name is ever found.
    func testReadsTheServerName() {
        XCTAssertEqual(ServerNameReader.read(Self.clientHello("www.blocked.example")), .name("www.blocked.example"))
    }

    // Mutant: reading only the first extension. Browsers send them in a random order.
    func testTheServerNameNeedNotBeTheFirstExtension() {
        let other: [UInt8] = [0x0A, 0x0A, 0, 0, 0x00, 0x33, 0, 3, 1, 2, 3]
        XCTAssertEqual(ServerNameReader.read(Self.clientHello("blocked.example", before: other)),
                       .name("blocked.example"))
    }

    // Mutant: answering `.none` (allow) for a hello that arrives in pieces, which large ones do.
    func testEveryPartialHelloAsksForMore() {
        let whole = Self.clientHello("blocked.example")
        for count in 0..<whole.count {
            XCTAssertEqual(ServerNameReader.read(whole.prefix(count)), .more, "\(count) bytes")
        }
    }

    // Mutant: assuming one TLS record per handshake message.
    func testAHelloSplitOverTwoRecordsIsJoined() {
        let message = Self.hello(extensions: Self.serverNameExtension("blocked.example"))
        for cut in [1, 3, 5, 60, message.count - 1] {
            let split = Data(Self.record(Array(message[..<cut])) + Self.record(Array(message[cut...])))
            XCTAssertEqual(ServerNameReader.read(split), .name("blocked.example"), "cut at \(cut)")
        }
    }

    // Mutant: indexing without a bounds check. A crash takes the Mac's network filter down, so no single wrong
    // byte anywhere in the message may do it.
    func testNoCorruptedByteCrashesTheReader() {
        let whole = [UInt8](Self.clientHello("blocked.example"))
        for index in whole.indices {
            for value in [UInt8(0x00), 0x01, 0x7F, 0xFF] {
                var damaged = whole
                damaged[index] = value
                _ = ServerNameReader.read(Data(damaged))
            }
        }
    }

    // Mutant: ignoring the inner lengths and reading past an extension into the next one.
    func testAnExtensionLongerThanTheMessageHasNoName() {
        var extensions = Self.serverNameExtension("blocked.example")
        extensions[3] = 0xFF
        XCTAssertEqual(ServerNameReader.read(Data(Self.record(Self.hello(extensions: extensions)))), .none)
    }

    // Mutant: `.more` for a complete hello with no name, which would hold the connection for ever.
    func testAHelloWithNoServerNameIsNone() {
        XCTAssertEqual(ServerNameReader.read(Data(Self.record(Self.hello(extensions: [])))), .none)
        XCTAssertEqual(ServerNameReader.read(Data(Self.record([0x02, 0x00, 0x00, 0x00]))), .none, "not a ClientHello")
    }

    // MARK: - HTTP

    // Mutant: a case-sensitive header name, or keeping the port, so the rule never matches.
    func testReadsTheHostHeader() {
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: blocked.example\r\n\r\n"), .name("blocked.example"))
        XCTAssertEqual(http("POST /a HTTP/1.1\r\nAccept: */*\r\nhOsT:blocked.example:8080\r\n"), .name("blocked.example"))
        XCTAssertEqual(http("CONNECT blocked.example:443 HTTP/1.1\r\n"), .name("blocked.example"))
    }

    // Mutant: reading a header line that has not finished arriving: `blocked.exam` is another site.
    func testAHalfHostHeaderAsksForMore() {
        XCTAssertEqual(http("GE"), .more)
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: blocked.exam"), .more)
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: blocked.example\r"), .more)
    }

    // Mutant: searching the whole request, so a form's text could name the site.
    func testTheBodyIsNotAHeader() {
        XCTAssertEqual(http("POST / HTTP/1.0\r\nAccept: */*\r\n\r\nHost: school.example\r\n"), .none)
    }

    // MARK: - Everything else

    // Mutant: holding connections that are neither TLS nor HTTP: mail, games, SSH.
    func testOtherProtocolsAreLetGoAtOnce() {
        XCTAssertEqual(http("SSH-2.0-OpenSSH"), .none)
        XCTAssertEqual(http("EHLO mail"), .none)
        XCTAssertEqual(ServerNameReader.read(Data([0x00, 0x01])), .none)
        XCTAssertEqual(ServerNameReader.read(Data([0x16, 0x00])), .none)
    }

    // Mutant: no cap, so a program that never ends its headers is held, and read again, without limit.
    func testAnEndlessHeaderIsGivenUp() {
        let endless = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: ServerNameReader.maximumBytes)
        XCTAssertEqual(http(endless), .none)
    }

    // Mutant: treating an address, or bytes that cannot be a name, as a name.
    func testAnAddressIsNotAName() {
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: 192.0.2.7\r\n\r\n"), .none)
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: [2001:db8::1]:80\r\n\r\n"), .none)
        XCTAssertEqual(http("GET / HTTP/1.1\r\nHost: bad host\r\n\r\n"), .none)
        XCTAssertTrue(ServerNameReader.isAddress("2001:db8::1"))
        XCTAssertFalse(ServerNameReader.isAddress("1.2.3.example"))
    }
}
