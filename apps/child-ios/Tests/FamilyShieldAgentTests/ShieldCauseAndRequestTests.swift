import XCTest
@testable import FamilyShieldAgent

/// U105, Codex's two runtime findings on #1279 (`7230316703`): the cause belongs to one shield, and the "request
/// sent" confirmation belongs to the server's answer.
final class ShieldCauseAndRequestTests: XCTestCase {

    /// 2030-02-04 16:53:20 UTC — an arbitrary fixed instant, so a failure prints a date, not "now".
    private let day = Date(timeIntervalSince1970: 1_900_000_000)

    private var causeDirectory: URL!

    override func setUp() {
        super.setUp()
        // #1787: the cause map is a file; each test gets its own folder so no run can see another's rows.
        causeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("shield-causes-\(UUID().uuidString)")
        ShieldCauseStore.directoryOverride = causeDirectory
        ShieldCauseStore.clear()
        DailyLimitRequestStore.clear()
    }

    override func tearDown() {
        ShieldCauseStore.clear()
        ShieldCauseStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: causeDirectory)
        DailyLimitRequestStore.clear()
        super.tearDown()
    }

    // MARK: - #1787: the cause survives the trip to the action extension

    /// The mutant this holds: the unlocked read-modify-write of the first version. Configurations drawn at the same
    /// moment each read the map, add their own row and write it back, so all but one row can be lost — the daily
    /// shield's tap then finds nothing and sends an ordinary access request (#1787, test iPhone, 12 Dec).
    func testConfigurationsDrawnAtOnceAllKeepTheirRow() {
        let count = 40
        XCTAssertLessThan(count, ShieldCauseStore.capacity, "the row stays inside the pruning bound")
        DispatchQueue.concurrentPerform(iterations: count) { index in
            XCTAssertTrue(ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: ["app:\(index)"]))
        }
        for index in 0..<count {
            XCTAssertEqual(ShieldCauseStore.timeRequestResetsAt(for: "app:\(index)"), day, "row \(index) was lost")
        }
    }

    /// The tap runs in another process, so what it reads is the file on disk, not anything held in memory here.
    func testTheCauseIsReadBackFromTheSharedFile() throws {
        let target = ShieldTargetKey.make("app", "Calculator")
        XCTAssertTrue(ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [target]))
        let file = causeDirectory.appendingPathComponent("shield-causes.json")
        let rows = try JSONDecoder().decode([String: ShieldCauseStore.Row].self, from: Data(contentsOf: file))
        XCTAssertEqual(rows[target], ShieldCauseStore.Row(s: 1, d: true, r: day.timeIntervalSince1970))
    }

    /// A store that cannot be written says so, so the configuration side can log it; the tap then finds no row and
    /// still never invents a time request.
    func testAStoreThatCannotBeWrittenSaysSoAndNeverInventsATimeRequest() throws {
        let blocker = causeDirectory.appendingPathExtension("file")
        try Data("x".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        ShieldCauseStore.directoryOverride = blocker
        XCTAssertEqual(ShieldCauseStore.recordFailure(.dailyLimit(resetsAt: day), for: ["app:A"]), .directory,
                       "the log names the step that failed")
        XCTAssertFalse(ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: ["app:A"]))
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: "app:A"))
        ShieldCauseStore.directoryOverride = causeDirectory
    }

    // MARK: - #1787 device row: the tap decides when the draw could not record

    private func decide(_ target: String, handler: String, daily: Date?, window: Bool = false,
                        otherStore: Bool = false) -> (resetsAt: Date?, source: ShieldTapCause.Source) {
        ShieldTapCause.timeRequestResetsAt(target: target, handler: handler, dailyLimitResetsAt: daily,
                                           anyWindowActive: window, otherStoreShieldsTarget: { otherStore })
    }

    /// The test iPhone, 12 Dec: `recorded=false`, then a tap on the category handler with no row. The daily limit
    /// is the only thing that can be holding the screen, so the tap asks for time.
    func testACategoryTapWithNoRowAsksForTimeWhenOnlyTheDailyLimitHolds() {
        let result = decide("category:C", handler: "category", daily: day)
        XCTAssertEqual(result.resetsAt, day)
        XCTAssertEqual(result.source, .derived)
    }

    /// A recorded row is the screen's own answer and always wins, both ways.
    func testARecordedRowWinsOverTheDerivation() {
        ShieldCauseStore.record(.window(.bedtime(endsAt: "07:00")), for: ["category:C"])
        let window = decide("category:C", handler: "category", daily: day)
        XCTAssertNil(window.resetsAt, "drawn as Bedtime, so it asks for access even with the limit spent")
        XCTAssertEqual(window.source, .recorded)
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: ["app:A"])
        XCTAssertEqual(decide("app:A", handler: "app", daily: nil).resetsAt, day)
    }

    /// Every condition holds the derivation back on its own: an app or web tap, no spent limit, a running window,
    /// or another OSRA store on that category.
    func testNothingButTheDailyLimitAloneDerivesATimeRequest() {
        XCTAssertNil(decide("app:A", handler: "app", daily: day).resetsAt, "the daily store shields categories only")
        XCTAssertNil(decide("web:W", handler: "web", daily: day).resetsAt)
        XCTAssertNil(decide("category:C", handler: "category", daily: nil).resetsAt, "the limit is not spent")
        XCTAssertNil(decide("category:C", handler: "category", daily: day, window: true).resetsAt,
                     "a routine or bedtime may be what the screen shows")
        XCTAssertNil(decide("category:C", handler: "category", daily: day, otherStore: true).resetsAt,
                     "the parent's rules, a group, Lock or Pause may be what the screen shows")
        XCTAssertEqual(decide("category:C", handler: "category", daily: nil).source, .none)
    }

    func testAnyWindowActiveSeesBedtimeAcrossMidnightAndNothingOutsideIt() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let late = ISO8601DateFormatter().date(from: "2030-02-04T23:30:00Z")!
        let noon = ISO8601DateFormatter().date(from: "2030-02-04T12:00:00Z")!
        XCTAssertTrue(ShieldText.anyWindowActive(now: late, timeZone: utc, bedtimeStart: "21:00", bedtimeEnd: "07:00",
                                                 routines: []))
        XCTAssertFalse(ShieldText.anyWindowActive(now: noon, timeZone: utc, bedtimeStart: "21:00", bedtimeEnd: "07:00",
                                                  routines: []))
        XCTAssertFalse(ShieldText.anyWindowActive(now: late, timeZone: utc, bedtimeStart: nil, bedtimeEnd: nil,
                                                  routines: []))
    }

    /// Unpairing also drops the first version's `UserDefaults` map, so nothing of it is left behind.
    func testClearRemovesTheLegacyDefaultsMap() {
        let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)
        defaults?.set(["app:A": ["s": 1.0, "d": 1.0, "r": 1.0]], forKey: "u105.shieldCauseByTarget")
        ShieldCauseStore.clear()
        XCTAssertNil(defaults?.object(forKey: "u105.shieldCauseByTarget"))
    }

    private func reporter() -> AlertReporter {
        AlertReporter(apiBaseURL: URL(string: "https://api.example.test")!, hmacSecret: "test-secret")
    }

    // MARK: - Finding 1: one cause per shield

    /// The mutant this holds: keep the cause in a single device-wide slot. B's configuration then erases A's — the
    /// exact failure Codex named — and the first assertion below fails.
    func testTwoShieldsKeepTheirOwnCauseEvenWhenOneIsDrawnAfterTheOther() {
        let appA = ShieldTargetKey.make("app", "A")
        let appB = ShieldTargetKey.make("app", "B")

        // A: Bedtime holds the app while the day's limit is also spent. The window is what the child sees, so the
        // tap must ask for access — the daily limit only speaks when nothing else explains the shield.
        let aSituation = ShieldText.resolve(window: .bedtime(endsAt: "07:00"), dailyLimitResetsAt: day)
        XCTAssertEqual(aSituation, .window(.bedtime(endsAt: "07:00")), "a window outranks a spent limit")

        // B: nothing else holds it, so the shield is the daily limit.
        let bSituation = ShieldText.resolve(window: nil, dailyLimitResetsAt: day)
        XCTAssertEqual(bSituation, .dailyLimit(resetsAt: day))

        ShieldCauseStore.record(aSituation, for: [appA])
        ShieldCauseStore.record(bSituation, for: [appB])

        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: appA),
                     "A was drawn as Bedtime, so its tap asks for access")
        XCTAssertEqual(ShieldCauseStore.timeRequestResetsAt(for: appB), day,
                       "B was drawn as the daily limit, so its tap asks for time")
    }

    /// #1594 review: an app the parent blocked outright, opened after the day's limit is spent, must not offer
    /// "Ask for more time" — granted minutes cannot lift an explicit block. The mutant this holds: drop the
    /// `explicitlyBlocked` check and the blocked app resolves to `.dailyLimit`.
    func testAnExplicitlyBlockedAppKeepsItsBlockedScreenWhenTheLimitIsSpent() {
        let situation = ShieldText.resolve(window: nil, dailyLimitResetsAt: day, explicitlyBlocked: true)
        XCTAssertEqual(situation, .window(nil), "an explicit block is not a daily limit")
        let target = ShieldTargetKey.make("app", "Blocked")
        ShieldCauseStore.record(situation, for: [target])
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: target), "its tap never sends a time request")
        XCTAssertEqual(ShieldText.resolve(window: nil, dailyLimitResetsAt: day, explicitlyBlocked: false),
                       .dailyLimit(resetsAt: day), "an unblocked app still gets the daily-limit shield")
    }

    func testAWindowDrawnAfterALimitKeepsItsOwnAccessRequest() {
        let target = ShieldTargetKey.make("app", "A")
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [target])
        ShieldCauseStore.record(.window(.routine(name: "Homework", endsAt: "19:00")), for: [target])
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: target),
                     "the same target redrawn as a window stops being a time request")
    }

    func testAnAppConfiguredThroughACategoryIsFoundByEitherToken() {
        let app = ShieldTargetKey.make("app", "A")
        let category = ShieldTargetKey.make("category", "C")
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [app, category])
        XCTAssertEqual(ShieldCauseStore.timeRequestResetsAt(for: app), day)
        XCTAssertEqual(ShieldCauseStore.timeRequestResetsAt(for: category), day)
    }

    func testAShieldThatWasNeverDrawnNeverInventsATimeRequest() {
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: ShieldTargetKey.make("app", "never-configured")))
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [])
        XCTAssertNil(ShieldCauseStore.cause(for: ""), "no targets means nothing recorded, not a crash")
    }

    func testTheMapKeepsTheNewestCausesAndPrunesTheOldest() {
        for index in 0..<(ShieldCauseStore.capacity + 8) {
            ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: ["app:\(index)"])
        }
        XCTAssertNil(ShieldCauseStore.cause(for: "app:0"), "the oldest entry is pruned")
        XCTAssertNotNil(ShieldCauseStore.cause(for: "app:\(ShieldCauseStore.capacity + 7)"),
                        "the newest entry survives")
    }

    // MARK: - Finding 2: confirmation follows the server

    func testACategoryKeyNeverCarriesTheDailyLimit() {
        // Codex's readback, case 1: a category is shared by every item in it. The item's key keeps the real
        // cause; the category key is written as "no limit", so a category-only tap asks for access rather than
        // sending a time request for whatever item happened to be configured last.
        let appA = ShieldTargetKey.make("app", "A")
        let appB = ShieldTargetKey.make("app", "B")
        let category = ShieldTargetKey.make("category", "C")
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [appA])
        ShieldCauseStore.record(.window(.bedtime(endsAt: "07:00")), for: [appB])
        ShieldCauseStore.record(.window(nil), for: [category])
        XCTAssertEqual(ShieldCauseStore.timeRequestResetsAt(for: appA), day)
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: appB))
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: category),
                     "the shared category entry never says 'daily limit'")
    }

    /// Round 3: the category overload is also how a category-wide daily shield is configured, so the situation is
    /// resolved once and used for the text **and** for every target of that shield. This row pins that shape, and
    /// the two rows below tie the copy to the action so the two cannot drift apart again.
    func testOneSituationDrivesBothTheTextAndTheRecordedCause() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/FamilyShieldAgent/ShieldConfiguration.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("let situation = resolved"),
                      "the resolved situation is used for the text and the cause, never a second answer")
        XCTAssertFalse(text.contains("conservative"),
                      "no blanket override: it stripped the daily shield's time request and the window line")
        XCTAssertTrue(text.contains("ShieldCauseStore.recordFailure(situation, for: [target])"),
                      "every target of this shield is filed with the same cause the text shows")
    }

    func testTheDailyLimitCopyAndItsActionAgree() {
        let text = ShieldText.make(situation: .dailyLimit(resetsAt: day), language: "en")
        let table = ShieldText.make(situation: .window(nil), language: "en")
        XCTAssertNotEqual(text.primaryButton, table.primaryButton,
                          "the daily limit offers a different button from a plain block")
        XCTAssertNotNil(ShieldCauseStore.timeRequestResetsAt(for: recordAndRead(.dailyLimit(resetsAt: day))),
                        "and its tap is the time request, matching what the button says")
    }

    func testAWindowCopyAndItsActionAgree() {
        XCTAssertNil(ShieldCauseStore.timeRequestResetsAt(for: recordAndRead(.window(.bedtime(endsAt: "07:00")))),
                     "a Bedtime shield asks for access, as its copy says")
    }

    private func recordAndRead(_ situation: ShieldText.Situation) -> String {
        let target = ShieldTargetKey.make("app", UUID().uuidString)
        ShieldCauseStore.record(situation, for: [target])
        return target
    }

    func testTheRequestKeyNamesItsOwnWindow() {
        // Case 2: retries inside one day collapse on the server, but tomorrow's ask is a different key.
        var reporter = self.reporter()
        var key: String?
        reporter.transport = { request, done in
            if let body = request.httpBody,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                key = json["dedupeKey"] as? String
            }
            done(200, nil)
        }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1",
                                   token: "shield:\(Int(day.timeIntervalSince1970))") { _ in }
        XCTAssertEqual(key, "child_time_request:shield:\(Int(day.timeIntervalSince1970))")
    }

    func testAnAnswerWithoutAStatusIsNotAcceptance() {
        // Case 3: "no status" used to fall through to success and confirm a request nobody received.
        var reporter = self.reporter()
        var answer: Bool?
        reporter.transport = { _, done in done(nil, nil) }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { answer = $0 }
        XCTAssertEqual(answer, false, "an absent status is not a 2xx")

        answer = nil
        reporter.transport = { _, done in done(199, nil) }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { answer = $0 }
        XCTAssertEqual(answer, false, "below 200 is not a 2xx")
    }

    func testTheConfirmationIsRecordedOnlyWhenTheServerAccepts() {
        ShieldTimeRequest.send(resetsAt: day, ask: { $0(false) })
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "a rejected ask leaves the shield asking")

        ShieldTimeRequest.send(resetsAt: day, ask: { $0(true) })
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(), day)
        XCTAssertEqual(
            ShieldText.resolve(window: nil, dailyLimitResetsAt: day,
                               requestSentResetsAt: DailyLimitRequestStore.recordedResetsAt(matching: day)),
            .dailyLimitRequestSent(resetsAt: day))
    }

    func testAReporterThatCannotBuildARequestAnswersRejected() {
        let reporter = AlertReporter(apiBaseURL: nil, hmacSecret: nil)
        var answer: Bool?
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { answer = $0 }
        XCTAssertEqual(answer, false, "no endpoint means nothing was sent, so nothing is confirmed")
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt())
    }

    func testTheReportersAnswerFollowsTheStatusCode() {
        var reporter = self.reporter()
        var answer: Bool?

        reporter.transport = { request, done in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/v1/alerts/internal") ?? false, "the signed agent route")
            done(204, nil)
        }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { answer = $0 }
        XCTAssertEqual(answer, true)

        answer = nil
        reporter.transport = { _, done in done(403, nil) }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { answer = $0 }
        XCTAssertEqual(answer, false, "a revoked device is not a delivered request")
    }

    func testTheRequestCarriesTheShapeTheParentsTimeCardReads() {
        var reporter = self.reporter()
        var payload: [String: Any] = [:]
        reporter.transport = { request, done in
            if let body = request.httpBody,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                payload = json
            }
            done(200, nil)
        }
        reporter.reportTimeRequest(minutes: 15, childId: "child-1") { _ in }

        XCTAssertEqual(payload["category"] as? String, "app_blocked")
        XCTAssertEqual(payload["dedupeKey"] as? String, "child_time_request:shield")
        let metadata = payload["metadata"] as? [String: Any]
        XCTAssertEqual(metadata?["requestType"] as? String, "time")
        XCTAssertEqual(metadata?["minutes"] as? String, "15")
        XCTAssertEqual(metadata?["reason"] as? String, "daily_limit")
    }

    func testAConfirmationBelongsToThePairingThatAsked() {
        // Codex's readback, case 4: a re-pair inside the same day must not inherit the previous pairing's line.
        DailyLimitRequestStore.record(resetsAt: day, childId: "child-a")
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(matching: day, childId: "child-a"), day)
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(matching: day, childId: "child-b"),
                     "the new pairing has asked for nothing")
    }

    func testALateAcceptedAnswerFromTheOldPairingDoesNotConfirmTheNewOne() {
        // Codex's second-round case 4: a deferred answer must not write over a newer pairing. The one that is
        // current when the callback lands decides; anything else is dropped, not stored.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-old",
                               currentPairing: { ("child-new", "device-new") }) { $0(true) }
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "a stale answer writes nothing at all")

        // And the same child re-paired to a new phone is a different pairing too: the child id alone is not enough.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-old",
                               currentPairing: { ("child-a", "device-new") }) { $0(true) }
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "same child, new device is still stale")

        // Matching pairing: it records, so the guard is not simply refusing everything.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-new",
                               currentPairing: { ("child-a", "device-new") }) { $0(true) }
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(matching: day, childId: "child-a",
                                                              deviceId: "device-new"), day)
    }

    func testANewerConfirmationSurvivesALateAnswerFromTheOlderPairing() {
        // The ordering case: the new pairing's ask was already accepted, then the old one's callback arrives.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-new",
                               currentPairing: { ("child-a", "device-new") }) { $0(true) }
        let accepted = DailyLimitRequestStore.recordedResetsAt()
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-old",
                               currentPairing: { ("child-a", "device-new") }) { $0(true) }
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(), accepted)
        XCTAssertEqual(DailyLimitRequestStore.recordedDeviceId(), "device-new",
                       "the older pairing cannot take the confirmation back")
    }

    func testUnpairingDropsTheConfirmationAndTheRecordedCauses() {
        DailyLimitRequestStore.record(resetsAt: day, childId: "child-a")
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [ShieldTargetKey.make("app", "A")])
        RuleStore.clear()
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "a new pairing must not inherit the confirmation")
        XCTAssertNil(ShieldCauseStore.cause(for: ShieldTargetKey.make("app", "A")),
                     "nor the cause of a shield drawn for the previous child")
    }

    func testAConsentResetInvalidatesADeferredAnswer() {
        // Round 3, case 2: pairing identity can stay the same across a consent reset, so the deferred answer must
        // also respect the lifecycle that allowed it.
        var deferred: ((Bool) -> Void)?
        // The pairing stays identical across the reset on purpose: the generation is the only thing that changes,
        // so this row cannot pass for the pairing guard's reason.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-a",
                               currentPairing: { ("child-a", "device-a") },
                               ask: { completion in deferred = completion })
        DailyLimitRequestStore.clear()      // the reset/consent cleanup that invalidates pending state
        deferred?(true)                     // the network's answer arrives afterwards
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "an answer from an invalidated state writes nothing")

        // Control: with no reset in between, the same path does record.
        var later: ((Bool) -> Void)?
        ShieldTimeRequest.send(resetsAt: day, childId: "child-a", deviceId: "device-a",
                               currentPairing: { ("child-a", "device-a") },
                               ask: { completion in later = completion })
        later?(true)
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(), day)
    }

    func testARecordWrittenUnderAnOlderGenerationIsRejected() {
        // Round 4, point 2: the check and the write can overlap with a cleanup. The record is bound to the
        // generation it was written under, so a write that lands after the reset is already void on read.
        let generationBeforeReset = DailyLimitRequestStore.generation
        DailyLimitRequestStore.clear()
        DailyLimitRequestStore.record(resetsAt: day, childId: "child-a", deviceId: "device-a",
                                      generation: generationBeforeReset)
        XCTAssertNotNil(DailyLimitRequestStore.recordedResetsAt(), "the record physically exists")
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(matching: day),
                     "but it belongs to an invalidated state and is not read")
    }

    func testTheConfirmationStopsApplyingWhenItsOwnResetPasses() {
        DailyLimitRequestStore.record(resetsAt: day)
        DailyLimitRequestStore.clearIfStale(now: day - 60)
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(), day, "still the same day")
        DailyLimitRequestStore.clearIfStale(now: day + 1)
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "the day turned over")
    }
}
