import XCTest
@testable import OSRAMacAgentFilter

/// One connection in, one verdict out: which name counts, and when the first bytes are needed.
final class FlowJudgeTests: XCTestCase {

    private let policy = FilterPolicy(blockedDomains: ["blocked.example"])

    // Mutant: ignoring the host name when there is no URL, which lets a named connection through.
    func testANameFromTheSystemIsEnough() throws {
        let url = try XCTUnwrap(URL(string: "https://www.blocked.example/page"))
        XCTAssertEqual(FlowJudge.judge(.init(url: url, transport: .tcp), policy: policy), .drop)
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "www.blocked.example", transport: .tcp), policy: policy), .drop)
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "school.example", transport: .tcp), policy: policy), .allow)
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "blocked.example", transport: .udp, remotePort: 443),
                                       policy: policy), .drop)
    }

    // Mutant: allowing a connection with no name, or taking its address for a name that matches no rule.
    func testAConnectionWithoutANameIsReadFirst() throws {
        XCTAssertEqual(FlowJudge.judge(.init(transport: .tcp, remotePort: 443), policy: policy), .readFirstBytes)
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "192.0.2.7", transport: .tcp), policy: policy), .readFirstBytes)
        let address = try XCTUnwrap(URL(string: "https://192.0.2.7/"))
        XCTAssertEqual(FlowJudge.judge(.init(url: address, transport: .tcp), policy: policy), .readFirstBytes)
    }

    // Mutant: dropping all UDP, which would break DNS and calls.
    func testOnlyHTTP3WithoutANameIsSentBackToTCP() {
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: 443), policy: policy), .drop)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: 53), policy: policy), .allow)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp), policy: policy), .allow)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .other), policy: policy), .allow)
    }

    // Mutant: holding connections for a family with no web rules, which slows the Mac for nothing.
    func testNoRulesAboutNamesTouchesNothing() {
        let open = FilterPolicy(allowedDomains: ["school.example"])
        XCTAssertEqual(FlowJudge.judge(.init(transport: .tcp), policy: open), .allow)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: 443), policy: open), .allow)
        let categories = FilterPolicy(categoryDomains: ["casino.example": "gambling"])
        XCTAssertEqual(FlowJudge.judge(.init(transport: .tcp), policy: categories), .readFirstBytes)
    }

    // Mutant: deciding on a partial read, or dropping a connection whose name cannot be read.
    func testTheFirstBytesDecide() {
        let blocked = ServerNameReaderTests.clientHello("www.blocked.example")
        XCTAssertEqual(FlowJudge.judge(firstBytes: blocked, policy: policy), .drop)
        XCTAssertEqual(FlowJudge.judge(firstBytes: blocked.prefix(40), policy: policy), .readFirstBytes)
        XCTAssertEqual(FlowJudge.judge(firstBytes: ServerNameReaderTests.clientHello("school.example"), policy: policy),
                       .allow)
        XCTAssertEqual(FlowJudge.judge(firstBytes: Data("SSH-2.0".utf8), policy: policy), .allow)
    }
}
