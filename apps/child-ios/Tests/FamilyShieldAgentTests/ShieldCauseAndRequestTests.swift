import XCTest
@testable import FamilyShieldAgent

/// U105, Codex's two runtime findings on #1279 (`7230316703`): the cause belongs to one shield, and the "request
/// sent" confirmation belongs to the server's answer.
final class ShieldCauseAndRequestTests: XCTestCase {

    /// 2030-02-04 16:53:20 UTC — an arbitrary fixed instant, so a failure prints a date, not "now".
    private let day = Date(timeIntervalSince1970: 1_900_000_000)

    override func setUp() {
        super.setUp()
        ShieldCauseStore.clear()
        DailyLimitRequestStore.clear()
    }

    override func tearDown() {
        ShieldCauseStore.clear()
        DailyLimitRequestStore.clear()
        super.tearDown()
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

    /// Mutant B found this gap: dropping the production write leaves the store-level row green, because the write
    /// site is inside `#if os(iOS)` and the macOS suite never compiles it. This row reads the source instead —
    /// the same technique the Android wiring tests use — so the wiring itself is pinned.
    func testTheCategoryKeyIsWrittenAsNoDailyLimitInTheSource() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/FamilyShieldAgent/ShieldConfiguration.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("ShieldCauseStore.record(.window(nil), for: categoryTargets.compactMap { $0 })"),
                      "a category key must be filed as no-limit, or a category-only tap can send a time request")
        XCTAssertTrue(text.contains("categoryTargets: [category.token.map"),
                      "and the category target must actually be passed in")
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
        // The send captures the pairing at call time; if it is accepted after the phone was re-paired, the record
        // names the old child and the reader for the new one ignores it.
        ShieldTimeRequest.send(resetsAt: day, childId: "child-old") { $0(true) }
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(matching: day, childId: "child-new"))
        XCTAssertEqual(DailyLimitRequestStore.recordedChildId(), "child-old")
    }

    func testUnpairingDropsTheConfirmationAndTheRecordedCauses() {
        DailyLimitRequestStore.record(resetsAt: day, childId: "child-a")
        ShieldCauseStore.record(.dailyLimit(resetsAt: day), for: [ShieldTargetKey.make("app", "A")])
        RuleStore.clear()
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "a new pairing must not inherit the confirmation")
        XCTAssertNil(ShieldCauseStore.cause(for: ShieldTargetKey.make("app", "A")),
                     "nor the cause of a shield drawn for the previous child")
    }

    func testTheConfirmationStopsApplyingWhenItsOwnResetPasses() {
        DailyLimitRequestStore.record(resetsAt: day)
        DailyLimitRequestStore.clearIfStale(now: day - 60)
        XCTAssertEqual(DailyLimitRequestStore.recordedResetsAt(), day, "still the same day")
        DailyLimitRequestStore.clearIfStale(now: day + 1)
        XCTAssertNil(DailyLimitRequestStore.recordedResetsAt(), "the day turned over")
    }
}
