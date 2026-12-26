import XCTest
@testable import FamilyShieldAgent

/// #1108: a new parent PIN from the Parent app. Every doubt keeps the old PIN.
final class ParentPinResetTests: XCTestCase {

    /// From `docs/test-vectors/parent-pin.tsv`: the hashes of two made-up PINs.
    private let hashA = "pbkdf2$120000$AAECAwQFBgcICQoLDA0ODw==$Zz5BjmcTJWsWodarg1ATvRcZTtRsaDM8dnrc7YvWMjo="
    private let hashB = "pbkdf2$120000$EBESExQVFhcYGRobHB0eHw==$w3JGjKsTuNWz429A4U2sMy5Z+H/T/k9H1f3U/rTwRWo="
    private let issued = Date(timeIntervalSince1970: 1_798_000_000)
    private var secrets: FlakySecretStore!

    override func setUp() {
        super.setUp()
        secrets = FlakySecretStore()
        AgentIdentityStore.secrets = secrets
        AgentIdentityStore.clear()
        ParentPinStore.clear()
        StubProtocol.reset()
        XCTAssertTrue(secrets.write(hashA, for: ParentPinStore.account))
    }

    override func tearDown() {
        ParentPinStore.clear()
        AgentIdentityStore.clear()
        AgentIdentityStore.secrets = InMemorySecretStore()
        StubProtocol.reset()
        super.tearDown()
    }

    private func command(_ id: String = "c1", hash: String? = nil, issuedAt: Date?? = nil, expiresAt: Date?? = nil) -> DeviceCommand {
        DeviceCommand(id: id, type: "reset_pin", payload: ["pinHash": hash ?? hashB],
                      issuedAt: issuedAt ?? issued, expiresAt: expiresAt ?? issued.addingTimeInterval(900))
    }

    private func apply(_ command: DeviceCommand, after seconds: TimeInterval = 5) -> ParentPinReset.Outcome {
        ParentPinReset.apply(command, now: issued.addingTimeInterval(seconds))
    }

    private var stored: String? { secrets.read(ParentPinStore.account) }

    private func addFailures() {
        var lockout = PinLockout()
        for _ in 0..<3 { lockout.recordFailure(now: issued) }
        ParentPinStore.saveLockout(lockout)
    }

    func testANewPinReplacesTheOldOneAndClearsTheWrongTries() {
        addFailures()
        XCTAssertEqual(apply(command()), .stored)
        XCTAssertEqual(stored, hashB)
        XCTAssertEqual(ParentPinStore.loadLockout(), PinLockout())
    }

    func testTheSameCommandAgainChangesNothing() {
        XCTAssertEqual(apply(command()), .stored)
        XCTAssertTrue(secrets.write(hashA, for: ParentPinStore.account)) // set again on the phone meanwhile
        addFailures()
        XCTAssertEqual(apply(command()), .alreadyApplied)
        XCTAssertEqual(stored, hashA)
        XCTAssertEqual(ParentPinStore.loadLockout().failures, 3)
    }

    func testAnOlderOrEquallyOldCommandIsRefused() {
        XCTAssertEqual(apply(command("c2")), .stored)
        XCTAssertEqual(apply(command("c1", hash: hashA, issuedAt: issued.addingTimeInterval(-1))), .refused(.outdated))
        XCTAssertEqual(apply(command("c3", hash: hashA)), .refused(.outdated))
        XCTAssertEqual(stored, hashB)
        XCTAssertEqual(apply(command("c4", hash: hashA, issuedAt: issued.addingTimeInterval(0.001))), .stored)
        XCTAssertEqual(stored, hashA)
    }

    func testACommandWithoutIdOrTimesIsRefused() {
        for bad in [command(" "), command(issuedAt: .some(nil)), command(expiresAt: .some(nil))] {
            XCTAssertEqual(apply(bad), .refused(.invalidCommand))
        }
        XCTAssertEqual(stored, hashA)
    }

    func testAnExpiredCommandIsRefusedFromTheExactMoment() {
        XCTAssertEqual(apply(command(), after: 900), .refused(.expired))
        XCTAssertEqual(stored, hashA)
        XCTAssertEqual(apply(command(), after: 899.9), .stored)
    }

    func testOnlyTheExactHashFormatIsTaken() {
        let parts = hashB.split(separator: "$").map(String.init)
        for bad in ["", "4729", hashB + "$", hashB + "\n", " " + hashB,
                    "pbkdf2$1000$\(parts[2])$\(parts[3])",
                    "pbkdf2$0120000$\(parts[2])$\(parts[3])",
                    "pbkdf2$120000$\(parts[3])$\(parts[2])",
                    "pbkdf2$120000$AAEC$\(parts[3])",
                    "pbkdf2$120000$\(parts[2])$"] {
            XCTAssertEqual(apply(command(hash: bad)), .refused(.invalidPinHash), bad)
        }
        XCTAssertEqual(apply(DeviceCommand(id: "c1", type: "reset_pin", issuedAt: issued,
                                           expiresAt: issued.addingTimeInterval(900))), .refused(.invalidPinHash))
        XCTAssertEqual(stored, hashA)
        XCTAssertTrue(ParentPinReset.isPrehashed(ParentPin.hash("4729") ?? ""), "what the phone writes itself")
    }

    func testAWriteThatDoesNotLandKeepsTheOldPinAndTheWrongTries() {
        addFailures()
        for fault in [FlakySecretStore.Fault.refuses(ParentPinStore.account), .refuses(ParentPinReset.account),
                      .losesOnce(ParentPinStore.account)] {
            secrets.fault = fault
            XCTAssertEqual(apply(command()), .refused(.writeFailed), "\(fault)")
            XCTAssertEqual(stored, hashA, "\(fault)")
            XCTAssertEqual(ParentPinStore.loadLockout().failures, 3, "\(fault)")
        }
        secrets.fault = nil
        XCTAssertEqual(apply(command()), .stored, "the same command may still succeed")
    }

    func testAReinstallAndAClearedPinForgetTheLastReset() {
        XCTAssertEqual(apply(command()), .stored)
        XCTAssertTrue(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertNil(secrets.read(ParentPinReset.account))
        XCTAssertEqual(apply(command()), .stored)
        ParentPinStore.clear()
        XCTAssertNil(secrets.read(ParentPinReset.account))
    }

    // MARK: - Through the command loop

    private func drain(_ fixture: [String: Any], date: String? = nil) async throws -> (CommandDrainer.Result, [String: Any]) {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
        StubProtocol.headers = date.map { ["Date": $0] }
        StubProtocol.response = (200, try JSONSerialization.data(withJSONObject: [fixture]))
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .notPaired }
        let ack = try XCTUnwrap(StubProtocol.requests.last { $0.request.url?.path.hasSuffix("/c1/ack") == true })
        return (result, try XCTUnwrap(JSONSerialization.jsonObject(with: ack.body) as? [String: Any]))
    }

    /// The server's `Date` header when the server's clock is `seconds` away from this phone's.
    private func header(_ seconds: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: Date().addingTimeInterval(seconds))
    }

    private func wire(expiresIn seconds: TimeInterval) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ["id": "c1", "type": "reset_pin", "payload": ["pinHash": hashB],
                "ts": formatter.string(from: Date().addingTimeInterval(-10)),
                "expiresAt": formatter.string(from: Date().addingTimeInterval(seconds))]
    }

    func testTheLoopStoresThePinAndAnswersOk() async throws {
        let (result, ack) = try await drain(wire(expiresIn: 600))
        XCTAssertEqual(result.handled, ["reset_pin"])
        XCTAssertEqual(ack["status"] as? String, "ok")
        XCTAssertNil(ack["detail"], "nothing about the PIN goes back")
        XCTAssertEqual(stored, hashB)
    }

    /// The phone's date is a day ahead, so by that date the command ended long ago.
    func testAPhoneDateADayAheadDoesNotStopAReset() async throws {
        let day: TimeInterval = 86_400
        let (_, ack) = try await drain(wire(expiresIn: 600 - day), date: header(-day))
        XCTAssertEqual(ack["status"] as? String, "ok")
        XCTAssertEqual(stored, hashB)
    }

    /// The phone's date is a day back, so by that date an expired command looks alive.
    func testAPhoneDateADayBackDoesNotReviveAnExpiredReset() async throws {
        let day: TimeInterval = 86_400
        let (_, ack) = try await drain(wire(expiresIn: day - 60), date: header(day))
        XCTAssertEqual(ack["detail"] as? [String: String], ["reason": "command_expired"])
        XCTAssertEqual(stored, hashA)
    }

    func testAnUnreadableServerDateLeavesThePhonesDate() async throws {
        let (_, ack) = try await drain(wire(expiresIn: 600), date: "yesterday")
        XCTAssertEqual(ack["status"] as? String, "ok")
        let (_, late) = try await drain(wire(expiresIn: -1), date: "yesterday")
        XCTAssertEqual(late["detail"] as? [String: String], ["reason": "command_expired"])
    }

    /// Time between the answer and the command counts, whatever happens to the phone's date meanwhile.
    func testTheRunningClockCarriesTheServersTimeOn() throws {
        let clock = try XCTUnwrap(ServerClock(header: "Sat, 26 Dec 2026 15:00:00 GMT", ticks: 100))
        XCTAssertEqual(clock.now(ticks: 100), Date(timeIntervalSince1970: 1_798_297_200))
        XCTAssertEqual(clock.now(ticks: 1_000), Date(timeIntervalSince1970: 1_798_298_100))
        XCTAssertNil(ServerClock(header: nil))
    }

    func testTheLoopAnswersFailedWithTheReason() async throws {
        let (result, ack) = try await drain(wire(expiresIn: -1))
        XCTAssertEqual(result.refused, ["reset_pin"])
        XCTAssertEqual(ack["status"] as? String, "failed")
        XCTAssertEqual(ack["detail"] as? [String: String], ["reason": "command_expired"])
        XCTAssertEqual(stored, hashA)
    }
}

/// An in-memory store that can refuse a write, or say yes and lose it once.
private final class FlakySecretStore: SecretStore {
    enum Fault: Equatable { case refuses(String), losesOnce(String) }
    var fault: Fault?
    private var values: [String: String] = [:]

    func read(_ account: String) -> String? { values[account] }
    func write(_ value: String, for account: String) -> Bool {
        if fault == .refuses(account) { return false }
        if fault == .losesOnce(account) { fault = nil; return true }
        values[account] = value
        return true
    }
    func delete(_ account: String) { values[account] = nil }
}
