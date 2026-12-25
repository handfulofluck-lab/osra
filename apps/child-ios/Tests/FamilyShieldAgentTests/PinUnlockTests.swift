import XCTest
@testable import FamilyShieldAgent

/// #2024: the parent PIN ends a Lock without internet. The stores are fakes; the real shields need a real iPhone.
final class PinUnlockTests: XCTestCase {
    private var shielded: Set<String> = []
    /// What the stores in `shielded` still block.
    private var parts: ShieldParts = .apps
    private var bedtimeRefuses = false
    private var calendar = Calendar(identifier: .gregorian)
    private let platformParts = PinUnlock.parts
    private let platformClearBedtime = PinUnlock.clearBedtime
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private let every: Set<String> = ["osraLock", "osraPauseInternet", "bedtime.bedtime"]

    override func setUp() {
        super.setUp()
        calendar.timeZone = TimeZone(identifier: "Asia/Dubai")!
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        StubProtocol.reset()
        defaults.set("21:30", forKey: "rules.bedtimeStart")
        defaults.set("06:45", forKey: "rules.bedtimeEnd")
        PinUnlock.parts = { [unowned self] in shielded.contains($0) ? parts : [] }
        PinUnlock.clearBedtime = { [unowned self] in if !bedtimeRefuses { shielded.remove("bedtime.bedtime") } }
    }

    override func tearDown() {
        PinUnlock.parts = platformParts
        PinUnlock.clearBedtime = platformClearBedtime
        AgentIdentityStore.clear()
        ParentPinStore.clear()
        PinReports.holdsUnlocks = false
        StubProtocol.reset()
        super.tearDown()
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    private func bedtimePolicy(_ now: Date) -> ShieldPolicy {
        ShieldPolicy.current(activity: "bedtime.bedtime", weekday: 1, now: now)
    }

    /// Mutant: offer it always -> a button that ends nothing, or a gate without a PIN behind it.
    func testTheButtonNeedsAPinAndSomethingToEnd() {
        shielded = every
        XCTAssertFalse(PinUnlock.isOffered, "no PIN set")
        XCTAssertTrue(ParentPinStore.set("4729"))
        for name in every {
            shielded = [name]
            XCTAssertTrue(PinUnlock.isOffered, name)
        }
        shielded = ["parentRules", "appGroups", "routine.0"]
        XCTAssertFalse(PinUnlock.isOffered, "limits and blocked apps are not what the PIN ends")
    }

    func testItClearsOnlyWhatIsOn() async {
        shielded = ["osraPauseInternet"]
        let shield = FakeShield(outcomes: [.cleared])
        let done = await PinUnlock.unlock(shield: shield, now: at(5, 22), calendar: calendar)
        XCTAssertEqual(done, .open)
        XCTAssertEqual(shield.calls, ["unshield internet"])
        XCTAssertNotEqual(bedtimePolicy(at(5, 22, 5)), .none, "no bedtime was on, so none is skipped")
    }

    /// Mutant: clear the store without remembering it -> the next rule sync starts the bedtime again.
    func testTheBedtimeStaysAwayThisNightOnly() async {
        shielded = every
        let done = await PinUnlock.unlock(shield: FakeShield(outcomes: [.cleared, .cleared]), now: at(5, 23), calendar: calendar)
        XCTAssertEqual(done, .open)
        XCTAssertFalse(shielded.contains("bedtime.bedtime"))
        XCTAssertEqual(bedtimePolicy(at(5, 23, 1)), .none)
        XCTAssertEqual(bedtimePolicy(at(6, 6, 44)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 6, 45)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 21, 30)), .none, "the next night is a bedtime again")
        XCTAssertNotEqual(bedtimePolicy(at(4, 22)), .none, "a date set back does not stretch it")
        RuleStore.clear()
        XCTAssertNotEqual(bedtimePolicy(at(5, 23, 1)), .none, "a new pairing starts with its own bedtime")
    }

    func testAfterMidnightItEndsTheSameMorning() async {
        shielded = ["bedtime.bedtime"]
        _ = await PinUnlock.unlock(shield: FakeShield(outcomes: []), now: at(6, 1), calendar: calendar)
        XCTAssertEqual(bedtimePolicy(at(6, 3)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 7)), .none)
    }

    /// The PIN screen stays open then, instead of saying that the phone is free.
    func testAShieldThatStaysIsNotASuccess() async {
        shielded = ["osraLock"]
        let lock = await PinUnlock.unlock(shield: FakeShield(outcomes: [.failed("shield_still_applied")]), now: at(5, 12), calendar: calendar)
        XCTAssertEqual(lock, .partlyOpen)
        shielded = ["bedtime.bedtime"]
        bedtimeRefuses = true
        let bedtime = await PinUnlock.unlock(shield: FakeShield(outcomes: []), now: at(5, 23), calendar: calendar)
        XCTAssertEqual(bedtime, .partlyOpen)
    }

    /// Mutant: look only at the apps -> the second try finds nothing to clear, calls the phone open and takes the
    /// button away while websites stay blocked.
    func testAHalfClearedShieldIsTriedAgain() async {
        XCTAssertTrue(ParentPinStore.set("4729"))
        for name in every {
            for left in [ShieldParts.apps, .websites, .webFilter] {
                shielded = [name]
                parts = left
                bedtimeRefuses = true
                for _ in 1...2 {
                    let done = await PinUnlock.unlock(shield: FakeShield(outcomes: [.failed("shield_still_applied")]),
                                                      now: at(5, 23), calendar: calendar)
                    XCTAssertEqual(done, .partlyOpen, "\(name) \(left)")
                    XCTAssertTrue(PinUnlock.isOffered, "\(name) \(left)")
                }
            }
        }
        shielded = []
        XCTAssertFalse(PinUnlock.isOffered)
    }

    // MARK: - What the server and the parents hear

    private func pair() {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    /// The server answers the report with `status` and has a Lock and an Unlock waiting.
    private func drain(reportStatus: Int, shield: FakeShield) async {
        StubProtocol.reset()
        StubProtocol.responder = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/pin-unlock") { return (reportStatus, Data()) }
            if path.hasSuffix("/commands") {
                return (200, self.json([["id": "c1", "type": "lock"], ["id": "c2", "type": "resume_internet"]]))
            }
            return (200, self.json(["command": [:]]))
        }
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session), shield: shield) {
            .failed("not used")
        }
    }

    private var paths: [String] { StubProtocol.requests.map { $0.request.url?.path ?? "" } }

    /// Mutant: poll first, or run the Lock anyway -> a Lock from before the PIN closes the phone again.
    func testNoLockRunsUntilTheServerKnowsOfTheUnlock() async {
        pair()
        PinReports.add()
        for status in [500, 401, 428] {
            let shield = FakeShield(outcomes: [])
            await drain(reportStatus: status, shield: shield)
            XCTAssertEqual(shield.calls, ["unshield internet"], "only what opens the phone runs")
            XCTAssertEqual(paths, ["/v1/devices/dev-1/pin-unlock", "/v1/devices/dev-1/commands",
                                   "/v1/devices/dev-1/commands/c2/ack"], "the Lock gets no answer, so it comes again")
        }
        let shield = FakeShield(outcomes: [])
        await drain(reportStatus: 204, shield: shield)
        XCTAssertEqual(shield.calls, ["shield lock", "unshield internet"])
        XCTAssertTrue(PinReports.load().isEmpty)
        await drain(reportStatus: 204, shield: FakeShield(outcomes: []))
        XCTAssertEqual(paths.first, "/v1/devices/dev-1/commands", "told once")
    }

    /// Mutant: keep a refused report -> one broken report, or an older server, stops every Lock for ever.
    func testAReportRefusedForGoodDoesNotStopLocks() async {
        pair()
        for status in [400, 404] {
            PinReports.add()
            let shield = FakeShield(outcomes: [])
            await drain(reportStatus: status, shield: shield)
            XCTAssertEqual(shield.calls.first, "shield lock")
            XCTAssertTrue(PinReports.load().isEmpty)
        }
    }

    func testTheReportSaysHowLongItWaitedByTheRunningClock() async throws {
        pair()
        let tap = SosClock(ticks: 1000, bootedAt: 5000)
        StubProtocol.responder = { _ in (500, Data()) }
        PinReports.add(clock: tap)
        let client = CommandClient(session: StubProtocol.session)
        let identity = try XCTUnwrap(AgentIdentityStore.load())
        await PinReports.flush(identity, client: client, clock: SosClock(ticks: 1060, bootedAt: 5000))
        await PinReports.flush(identity, client: client, clock: SosClock(ticks: 40, bootedAt: 9000))
        let bodies = StubProtocol.requests.compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        XCTAssertEqual(bodies.map { $0["waitedMs"] as? Int }, [60_000, nil], "nothing after a restart")
        XCTAssertEqual(bodies[0]["id"] as? String, bodies[1]["id"] as? String, "the same report")
        XCTAssertEqual(StubProtocol.requests[0].request.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")
    }

    /// Mutant: report only the first -> the parents don't hear that somebody goes on trying.
    func testEveryLockoutIsReportedAsFromAndroid() async throws {
        XCTAssertTrue(ParentPinStore.set("4729"))
        for _ in 0..<5 { _ = ParentPinStore.check("1357", now: at(5, 12)) }
        XCTAssertTrue(PinReports.load().isEmpty, "an unpaired phone has nobody to tell")
        XCTAssertTrue(ParentPinStore.set("4729"))
        pair()
        for _ in 0..<4 { _ = ParentPinStore.check("1357", now: at(5, 12)) }
        XCTAssertTrue(PinReports.load().isEmpty)
        for _ in 0..<3 { _ = ParentPinStore.check("1357", now: at(5, 12)) } // the fifth; the others come while it waits
        _ = ParentPinStore.check("1357", now: at(5, 13))
        XCTAssertEqual(PinReports.load().map(\.failures), [5, 6])
        StubProtocol.responder = { _ in (201, Data()) }
        let waiting = await PinReports.flush(try XCTUnwrap(AgentIdentityStore.load()),
                                             client: CommandClient(session: StubProtocol.session))
        XCTAssertFalse(waiting, "wrong tries never hold back a Lock")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(StubProtocol.requests.first).body) as? [String: Any])
        XCTAssertEqual(body["category"] as? String, "tamper")
        XCTAssertEqual((body["metadata"] as? [String: Any])?["type"] as? String, "parent_pin_locked")
        XCTAssertTrue(try XCTUnwrap(body["dedupeKey"] as? String).hasPrefix("dev-1|parent_pin_locked|"))
        XCTAssertTrue(PinReports.load().isEmpty)
    }

    // MARK: - The open page

    /// Mutant: tell the server after a failed unlock, or report each try -> the Parent app shows an open phone, or
    /// the parents get two messages.
    @MainActor
    func testAFailedUnlockSaysSoAndIsReportedOnceWhenThePhoneOpens() async throws {
        pair()
        var results: [PinUnlock.Result] = [.partlyOpen, .open]
        var told = 0
        let attempt = PinUnlockAttempt(unlock: { _, _ in results.removeFirst() }, tellServer: { told += 1 })
        let first = await attempt.open(for: .untilLocked)
        XCTAssertEqual(first, L10n.tr("sos_retry"))
        XCTAssertEqual(told, 0)
        // A push wakes the app meanwhile: the report waits, and so does every Lock.
        await drain(reportStatus: 204, shield: FakeShield(outcomes: []))
        XCTAssertFalse(paths.contains { $0.hasSuffix("/pin-unlock") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("/c1/ack") })
        let second = await attempt.open(for: .untilLocked)
        XCTAssertNil(second)
        attempt.end() // the page goes away
        XCTAssertEqual(told, 1)
        XCTAssertEqual(PinReports.load().count, 1)
        await drain(reportStatus: 204, shield: FakeShield(outcomes: []))
        XCTAssertEqual(paths.filter { $0.hasSuffix("/pin-unlock") }.count, 1)
        XCTAssertTrue(PinReports.load().isEmpty)
    }

    /// Mutant: forget to tell the server on Close -> the parents never hear of a right PIN.
    @MainActor
    func testAFailedUnlockThenCloseIsReportedOnce() async {
        pair()
        XCTAssertTrue(ParentPinStore.set("4729"))
        var told = 0
        let attempt = PinUnlockAttempt(unlock: { _, _ in .partlyOpen }, tellServer: { told += 1 })
        _ = await attempt.open(for: .untilLocked)
        attempt.end()
        attempt.end() // Close, and then the page disappears
        XCTAssertEqual(told, 1)
        XCTAssertEqual(PinReports.load().map(\.failures), [nil])
        XCTAssertEqual(ParentPinStore.loadLockout().failures, 0)
    }

    /// Mutant: count or report something on Close.
    @MainActor
    func testCloseWithoutARightPinChangesNothing() {
        pair()
        XCTAssertTrue(ParentPinStore.set("4729"))
        for _ in 0..<3 { _ = ParentPinStore.check("1357", now: at(5, 12)) }
        shielded = every
        var told = 0
        let attempt = PinUnlockAttempt(unlock: { _, _ in XCTFail("no right PIN"); return .open }, tellServer: { told += 1 })
        attempt.end()
        XCTAssertEqual(told, 0)
        XCTAssertTrue(PinReports.load().isEmpty)
        XCTAssertEqual(ParentPinStore.loadLockout().failures, 3)
        XCTAssertEqual(shielded, every)
    }

    func testANewPairingNeverSendsTheOldFamilysReport() async {
        pair()
        PinReports.add()
        XCTAssertEqual(PinReports.load().count, 1)
        AgentIdentityStore.clear()
        XCTAssertTrue(PinReports.load().isEmpty)
    }
}
