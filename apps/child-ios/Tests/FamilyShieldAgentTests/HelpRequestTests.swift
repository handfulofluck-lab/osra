import XCTest
@testable import FamilyShieldAgent

/// #2031 "Ask for help" on the phone, with a fake server. The names, the tap and the pairing decide what leaves it.
@MainActor
final class HelpRequestTests: XCTestCase {
    private struct Offline: Error {}

    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var requests: [URLRequest] = []
    private var info = (200, HelpRequestTests.on(["Sara", "Omar"], key: "k1"))
    private var sendAnswers: [(Int, String)?] = [(201, #"{"id":"hr-1","createdAt":"2027-01-02T10:00:00.000Z"}"#)]
    private var takeBackAnswer: (Int, String)? = (200, #"{"deleted":true}"#)
    private var ids = 0
    private var duringRequest: (() -> Void)?

    private static func on(_ names: [String], key: String, max: Int = 500) -> String {
        let people = names.map { #"{"displayName":"\#($0)"}"# }.joined(separator: ",")
        return #"{"enabled":true,"recipients":[\#(people)],"recipientsKey":"\#(key)","maxMessageLength":\#(max)}"#
    }

    override func setUp() async throws {
        try await super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        pair("dev-1")
    }

    override func tearDown() async throws {
        AgentIdentityStore.clear()
        try await super.tearDown()
    }

    private func pair(_ device: String) {
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: device,
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func makeController() -> HelpRequestController {
        var environment = HelpRequestEnvironment()
        environment.now = { self.now }
        environment.newId = {
            self.ids += 1
            return "id-\(self.ids)"
        }
        environment.perform = { request in try await self.answer(request) }
        return HelpRequestController(environment: environment)
    }

    private func answer(_ request: URLRequest) throws -> (status: Int, body: Data) {
        requests.append(request)
        duringRequest?()
        let answer: (Int, String)?
        switch request.url?.lastPathComponent {
        case "recipients": answer = info
        case "take-back": answer = takeBackAnswer
        default: answer = sendAnswers.count > 1 ? sendAnswers.removeFirst() : sendAnswers[0]
        }
        guard let answer else { throw Offline() }
        return (answer.0, Data(answer.1.utf8))
    }

    private var sends: [[String: String]] {
        requests.filter { $0.url?.lastPathComponent == "internal" }
            .compactMap { $0.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } }
    }

    private func ready(_ text: String = "please talk to me") async -> HelpRequestController {
        let help = makeController()
        await help.refresh()
        help.message = text
        return help
    }

    // MARK: - What an answer means

    /// Mutant: accept any 200 -> a Wi-Fi login page reads "Sent".
    func testOnlyTheServersStoredMessageCountsAsSent() {
        XCTAssertEqual(HelpRequestPolicy.outcome(status: 201, body: Data(#"{"id":"a"}"#.utf8)), .sent(id: "a"))
        XCTAssertEqual(HelpRequestPolicy.outcome(status: 200, body: Data(#"{"id":"a"}"#.utf8)), .sent(id: "a"))
        for body in ["<html>Sign in</html>", "{}", #"{"id":""}"#, ""] {
            XCTAssertEqual(HelpRequestPolicy.outcome(status: 200, body: Data(body.utf8)), .notSent, body)
        }
        XCTAssertEqual(HelpRequestPolicy.outcome(status: 409, body: nil), .recipientsChanged)
        XCTAssertEqual(HelpRequestPolicy.outcome(status: 429, body: nil), .tooMany)
        for status in [400, 403, 404, 428] { XCTAssertEqual(HelpRequestPolicy.outcome(status: status, body: nil), .refused) }
        for status in [0, 302, 401, 500, 503] { XCTAssertEqual(HelpRequestPolicy.outcome(status: status, body: nil), .notSent) }
    }

    // MARK: - Is it offered, and who reads it

    func testTheRowIsHiddenUntilTheServerSaysItIsOn() async {
        let help = makeController()
        XCTAssertFalse(help.isOffered)
        info = (200, #"{"enabled":false}"#)
        await help.refresh()
        XCTAssertFalse(help.isOffered)
        info = (200, Self.on(["Sara", "Omar"], key: "k1"))
        await help.refresh()
        XCTAssertTrue(help.isOffered)
        XCTAssertEqual(help.names, ["Sara", "Omar"])
        XCTAssertEqual(help.maxLength, 500)
        info = (200, #"{"enabled":false}"#)
        await help.refresh()
        XCTAssertFalse(help.isOffered, "switched off again")
    }

    func testWithoutNamesNothingCanBeSent() async {
        for body in [Self.on([], key: "k1"), Self.on(["Sara"], key: ""), #"{"enabled":true}"#, "<html>"] {
            info = (200, body)
            let help = await ready()
            XCTAssertFalse(help.isOffered, body)
            XCTAssertFalse(help.canSend, body)
            await help.send()
        }
        XCTAssertTrue(sends.isEmpty)
    }

    func testALostConnectionKeepsTheNamesAndTheText() async {
        let help = await ready("hello")
        info = (503, "")
        await help.refresh()
        XCTAssertEqual(help.phase, .writing)
        XCTAssertEqual(help.names, ["Sara", "Omar"])
        XCTAssertEqual(help.message, "hello")
    }

    // MARK: - Sending

    func testNothingIsSentBeforeTheTapAndNothingIsSentAgainByItself() async {
        sendAnswers = [nil]
        let help = await ready()
        XCTAssertTrue(sends.isEmpty)
        await help.send()
        XCTAssertEqual(sends.count, 1)
        XCTAssertEqual(help.problem, .notSent)
        XCTAssertEqual(help.message, "please talk to me", "the text is still there to send again")
        await help.refresh()
        XCTAssertEqual(sends.count, 1)
    }

    func testTheRequestIsSignedAndCarriesWhatTheChildSaw() async throws {
        let help = await ready("  please talk to me \n")
        await help.send()
        XCTAssertEqual(help.phase, .sent)
        XCTAssertEqual(help.message, "")
        XCTAssertEqual(sends.first, ["childId": "child-1", "deviceId": "dev-1", "clientRequestId": "id-1",
                                     "recipientsKey": "k1", "message": "please talk to me"])
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.invalid/v1/help-requests/internal")
        let body = try XCTUnwrap(request.httpBody)
        let time = try XCTUnwrap(request.value(forHTTPHeaderField: InternalSigner.timestampHeader))
        let nonce = try XCTUnwrap(request.value(forHTTPHeaderField: InternalSigner.nonceHeader))
        XCTAssertEqual(request.value(forHTTPHeaderField: InternalSigner.signatureHeader),
                       InternalSigner.hmacHex(secret: "hmac", data: InternalSigner.signingBytes(timestamp: time, nonce: nonce, body: body)))
    }

    /// Mutant: a new id for every tap -> a lost answer makes two messages.
    func testTheSameWordsKeepTheirIdAndOtherWordsGetANewOne() async {
        sendAnswers = [nil]
        let help = await ready("one")
        await help.send()
        await help.send()
        help.message = "two"
        await help.send()
        XCTAssertEqual(sends.map { $0["clientRequestId"] }, ["id-1", "id-1", "id-2"])
    }

    func testChangedPeopleAreShownBeforeTheChildSendsAgain() async {
        sendAnswers = [(409, #"{"error":"recipients_changed"}"#), (201, #"{"id":"hr-2"}"#)]
        let help = await ready()
        info = (200, Self.on(["Sara"], key: "k2"))
        await help.send()
        XCTAssertEqual(help.problem, .recipientsChanged)
        XCTAssertEqual(help.names, ["Sara"])
        XCTAssertEqual(sends.count, 1, "it waits for a new tap")
        await help.send()
        XCTAssertEqual(sends.last?["recipientsKey"], "k2")
        XCTAssertEqual(help.phase, .sent)
    }

    func testAnEmptyOrTooLongMessageCanNotBeSent() async {
        info = (200, Self.on(["Sara"], key: "k1", max: 5))
        let help = await ready(" \n ")
        XCTAssertFalse(help.canSend)
        help.message = "123456"
        XCTAssertFalse(help.canSend)
        help.message = " 12345 "
        XCTAssertTrue(help.canSend)
        help.message = "👋🏽👋🏽👋🏽"
        XCTAssertEqual(help.length, 6, "counted like the server")
        XCTAssertFalse(help.canSend)
    }

    /// Mutant: count or send the text as it was pasted -> the phone refuses what the server accepts.
    func testPastedWindowsLineBreaksCountAsOne() async {
        let help = await ready()
        help.maxLength = 500
        let half = String(repeating: "a", count: 249)
        for lineBreak in ["\r\n", "\r", "\n"] {
            help.message = half + lineBreak + lineBreak + half
            XCTAssertEqual(help.length, 500)
            XCTAssertTrue(help.canSend)
            help.message += "b"
            XCTAssertEqual(help.length, 501)
            XCTAssertFalse(help.canSend)
        }
        help.message = half + "\r\n\r\n" + half
        await help.send()
        XCTAssertEqual(sends.last?["message"], half + "\n\n" + half)
        XCTAssertEqual(help.phase, .sent)
    }

    // MARK: - Taking back

    func testTakeBackLeavesTheListOnlyWhenTheServerDeletedIt() async throws {
        let help = await ready()
        await help.send()
        let sent = try XCTUnwrap(help.sentMessages.first)
        takeBackAnswer = (200, "<html>Sign in</html>")
        await help.takeBack(sent)
        XCTAssertEqual(help.problem, .notDeleted)
        XCTAssertEqual(help.sentMessages, [sent])
        takeBackAnswer = (200, #"{"deleted":true}"#)
        await help.takeBack(sent)
        XCTAssertNil(help.problem)
        XCTAssertTrue(help.sentMessages.isEmpty)
        XCTAssertTrue(HelpSentStore.load(now: now).isEmpty)
    }

    /// Mutant: delete on the first tap -> a slip of the finger loses a call for help.
    func testTakeBackAsksOnceBeforeItDeletes() async throws {
        let help = await ready()
        await help.send()
        let sent = try XCTUnwrap(help.sentMessages.first)
        let before = requests.count
        help.askToTakeBack(sent)
        XCTAssertEqual(help.askingToTakeBack, sent)
        help.keepMessage()
        await Task.yield()
        XCTAssertNil(help.askingToTakeBack)
        XCTAssertEqual(help.sentMessages, [sent])
        XCTAssertEqual(HelpSentStore.load(now: now), [sent])
        XCTAssertEqual(requests.count, before, "cancelling sends nothing")

        help.askToTakeBack(sent)
        await help.takeBack(sent)
        XCTAssertNil(help.askingToTakeBack)
        XCTAssertTrue(help.sentMessages.isEmpty)
        XCTAssertEqual(requests.dropFirst(before).map { $0.url?.lastPathComponent }, ["take-back"])
    }

    func testThePhoneKeepsNoTextAndForgetsAfterThirtyDays() async throws {
        let help = await ready("a secret")
        await help.send()
        let stored = try XCTUnwrap(UserDefaults(suiteName: AgentIdentityStore.suiteName)?.data(forKey: HelpSentStore.key))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("secret"))
        now += 30 * 24 * 60 * 60 - 1
        XCTAssertEqual(HelpSentStore.load(now: now).count, 1)
        now += 1
        XCTAssertTrue(HelpSentStore.load(now: now).isEmpty)
    }

    // MARK: - Another family

    func testANewPairingForgetsTheOldFamily() async {
        let help = await ready("for the old family")
        await help.send()
        help.close()
        help.message = "still writing"
        duringRequest = { self.pair("dev-2") }
        await help.send()
        XCTAssertFalse(help.isOffered)
        XCTAssertEqual(help.message, "")
        XCTAssertTrue(help.names.isEmpty)
        XCTAssertTrue(help.sentMessages.isEmpty)
        XCTAssertTrue(HelpSentStore.load(now: now).isEmpty, "a new pairing clears the list")

        // The same when nothing was on its way: the old family's text can't go to the new one.
        duringRequest = nil
        await help.refresh()
        help.message = "for dev-2"
        pair("dev-3")
        let before = sends.count
        await help.send()
        XCTAssertEqual(sends.count, before)
        XCTAssertEqual(help.message, "")
    }

    /// #690: one "removed" answer to this route changes nothing; the rules route confirms it a minute later.
    /// Here this route hears it first, while the page is open, so the app must plan the second question itself.
    /// Mutants: forgetting at the first answer -> one wrong answer loses the child's text; not noting it; not
    /// planning the second question; leaving the page open.
    func testARemovedPhoneUnpairsAndForgets() async {
        let clearShields = DeviceRevocation.clearShields
        DeviceRevocation.clearShields = {}
        let first = now
        DeviceRevocation.now = { first }
        defer {
            DeviceRevocation.clearShields = clearShields
            DeviceRevocation.now = { Date() }
            DeviceRevocation.forgetPending()
            StubProtocol.reset()
        }
        let help = await ready("for the old family")
        info = (401, #"{"error":"device_revoked"}"#)
        StubProtocol.response = (401, Data(#"{"error":"device_revoked"}"#.utf8))
        help.isOpen = true
        var waited: [TimeInterval] = []
        await help.refreshWhileOpen {
            await DeviceRevocation.confirmWhileOpen(session: StubProtocol.session) { seconds in
                waited.append(seconds)
                let (offered, open, text) = await (help.isOffered, help.isOpen, help.message)
                XCTAssertTrue(offered && open, "the first answer changes nothing")
                XCTAssertEqual(text, "for the old family")
                XCTAssertNotNil(AgentIdentityStore.load())
                DeviceRevocation.now = { first + seconds }
            }
        }
        XCTAssertEqual(waited, [61])
        XCTAssertNil(AgentIdentityStore.load())
        XCTAssertFalse(help.isOpen)
        XCTAssertFalse(help.isOffered)
        XCTAssertEqual(help.message, "")
    }

    // MARK: - Words

    func testEveryLineExistsInSevenLanguages() throws {
        let en = try table("en").filter { $0.key.hasPrefix("help_") }
        XCTAssertEqual(en.count, 21)
        for language in ["ar", "fr", "id", "ms", "tr", "ur"] {
            let lines = try table(language)
            for (key, english) in en {
                let line = try XCTUnwrap(lines[key], "\(language) has no \(key)")
                XCTAssertNotEqual(line, english, "\(language) \(key) is still English")
            }
        }
    }

    /// Mutant: use the phone's region -> "12/23/26, 5:22 PM", which can be read as another day.
    func testTheDateHasTheMonthAsAWordAndTwentyFourHoursInEveryRegion() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Dubai"))
        let date = Date(timeIntervalSince1970: 1_798_032_120) // 23 Dec 2026, 17:22 in Dubai
        for language in ["en", "ar", "fr", "id", "ms", "tr", "ur"] {
            let texts = ["US", "AE", "SA"].map {
                HelpText.date(date, locale: Locale(identifier: "\(language)_\($0)"), timeZone: zone)
            }
            XCTAssertEqual(Set(texts).count, 1, "\(language) follows the region: \(texts)")
            let text = texts[0]
            XCTAssertTrue(text.contains("23") && text.contains("2026"), text)
            XCTAssertTrue(text.hasSuffix(" 17:22"), text)
            XCTAssertFalse(text.contains("/") || text.contains("12"), "the month is a word: \(text)")
        }
        XCTAssertEqual(HelpText.date(date, locale: Locale(identifier: "en_US"), timeZone: zone), "Dec 23, 2026 17:22")
        XCTAssertTrue(HelpText.date(date, locale: Locale(identifier: "ar_AE"), timeZone: zone).contains("ديسمبر"))
    }

    private func table(_ language: String) throws -> [String: String] {
        let path = try XCTUnwrap(Bundle.module.path(forResource: "Localizable", ofType: "strings",
                                                    inDirectory: nil, forLocalization: language))
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
    }
}
