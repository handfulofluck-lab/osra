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
        let flow = FlowJudge.Flow(transport: .tcp, remotePort: 443)
        let blocked = ServerNameReaderTests.clientHello("www.blocked.example")
        XCTAssertEqual(FlowJudge.judge(firstBytes: blocked, of: flow, policy: policy), .drop)
        XCTAssertEqual(FlowJudge.judge(firstBytes: blocked.prefix(40), of: flow, policy: policy), .readMore)
        XCTAssertEqual(FlowJudge.judge(firstBytes: ServerNameReaderTests.clientHello("school.example"), of: flow,
                                       policy: policy), .allow(name: "school.example"))
        XCTAssertEqual(FlowJudge.judge(firstBytes: Data("SSH-2.0".utf8), of: flow, policy: policy), .allow(name: nil))
    }

    // MARK: - Pause (#990)

    private let paused = FilterPolicy(pausedInternet: true,
                                      helplineDomains: ["help.example"],
                                      controlHosts: ["api.osra.example"])

    // Mutant: a pause that stops only connections with a name, so apps that hide theirs stay online.
    func testAPauseStopsTheInternetWithOrWithoutAName() {
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "school.example", transport: .tcp), policy: paused), .drop)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: 3478), policy: paused), .drop)
        XCTAssertEqual(FlowJudge.judge(.init(transport: .other), policy: paused), .drop)
        let nameless = FlowJudge.Flow(transport: .tcp, remotePort: 5228)
        XCTAssertEqual(FlowJudge.judge(nameless, policy: paused), .readFirstBytes)
        XCTAssertEqual(FlowJudge.judge(firstBytes: Data("SSH-2.0".utf8), of: nameless, policy: paused), .drop)
    }

    // Mutant: a pause that also cuts Resume, the helplines, or the address look-ups both need.
    func testAPauseLeavesTheWayBackAndTheHelplinesOpen() {
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "api.osra.example", transport: .tcp), policy: paused), .allow)
        XCTAssertEqual(FlowJudge.judge(.init(hostname: "x.api.osra.example", transport: .tcp), policy: paused), .drop,
                       "only the server itself, not every name under it")
        let nameless = FlowJudge.Flow(transport: .tcp, remotePort: 443)
        XCTAssertEqual(FlowJudge.judge(firstBytes: ServerNameReaderTests.clientHello("chat.help.example"), of: nameless,
                                       policy: paused), .allow(name: "chat.help.example"))
        for port in [53, 67, 547] {
            XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: port), policy: paused), .allow, "\(port)")
        }
        XCTAssertEqual(FlowJudge.judge(.init(transport: .udp, remotePort: 9100, isLocal: true), policy: paused), .allow,
                       "a printer is not the internet")
    }

    // Mutant: judging new connections only, so the video that is playing goes on through a pause, and an open
    // page survives a new block.
    func testAnOpenConnectionIsJudgedAgain() {
        let video = FlowJudge.Flow(hostname: "video.example", transport: .udp, remotePort: 443)
        XCTAssertTrue(FlowJudge.isAllowed(video, policy: policy))
        XCTAssertFalse(FlowJudge.isAllowed(video, policy: paused))
        XCTAssertFalse(FlowJudge.isAllowed(video, policy: FilterPolicy(blockedDomains: ["video.example"])))
    }

    // Mutant: a wrong mask or range, which would open part of the internet during a pause.
    func testOnlyThisNetworkIsLocal() {
        for address in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.1.1",
                        "224.0.0.251", "255.255.255.255", "::1", "fe80::1%en0", "fd00::1", "ff02::fb",
                        "::ffff:192.168.1.1"] {
            XCTAssertTrue(NetworkAddress.isLocal(address), address)
        }
        for address in ["8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "169.253.0.1", "240.0.0.1",
                        "2001:db8::1", "::ffff:8.8.8.8", "::2", "school.example", "10.example", ""] {
            XCTAssertFalse(NetworkAddress.isLocal(address), address)
        }
    }
}
