import XCTest
@testable import FamilyShieldAgent

/// 5.5 PR D (#372): the command queue and the push token, against a stubbed server (`StubProtocol`).
/// The live run is `IntegrationTests/LiveAPITests` cases 7 and 8.
final class DeviceCommandsTests: XCTestCase {

    private let base = URL(string: "https://api.example.invalid")!
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!

    override func setUp() {
        super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        StubProtocol.reset()
    }

    override func tearDown() {
        AgentIdentityStore.clear()
        StubProtocol.reset()
        super.tearDown()
    }

    private func pair(deviceId: String = "dev-1") {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: base, deviceToken: "device-jwt", deviceId: deviceId,
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    private func ackBodies() -> [[String: Any]] {
        StubProtocol.requests.filter { $0.request.url?.path.hasSuffix("/ack") == true }
            .compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
    }

    // MARK: - Which commands this agent handles

    func testRuleAndConsentCommandsSyncTheRulesAndTheRestAreRefused() {
        XCTAssertEqual(CommandAction.forType("rules_updated"), .syncRules)
        XCTAssertEqual(CommandAction.forType("consent_revoked"), .consentRevoked)
        XCTAssertEqual(CommandAction.forType("consent_granted"), .syncRules)
        XCTAssertEqual(CommandAction.forType("bonus_time"), .bonusTime)
        XCTAssertEqual(CommandAction.forType("ring"), .ring)
        XCTAssertEqual(CommandAction.forType("stop_ring"), .stopRing)
        // #1089: the device lock and the internet pause are Screen Time stores on iOS now.
        XCTAssertEqual(CommandAction.forType("lock"), .shield(.lock))
        XCTAssertEqual(CommandAction.forType("pause"), .shield(.lock), "pause shares the lock store")
        XCTAssertEqual(CommandAction.forType("unlock"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("resume"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("pause_internet"), .shield(.internet))
        XCTAssertEqual(CommandAction.forType("resume_internet"), .unshield(.internet))
        for type in ["show_reset_code", "something_new"] {
            XCTAssertEqual(CommandAction.forType(type), .unsupported, type)
        }
    }

    // MARK: - Bonus command decoding

    private func pollCommands(_ fixtures: [[String: Any]]) async throws -> [DeviceCommand] {
        pair()
        StubProtocol.response = (200, json(fixtures))
        let identity = try XCTUnwrap(AgentIdentityStore.load())
        return try await CommandClient(session: StubProtocol.session).poll(identity).commands
    }

    func testBonusCommandDecodesTheGrantFromTheServerTimestamp() async throws {
        // A formatter without fractional seconds rejects the server's `toISOString()` timestamp.
        let commands = try await pollCommands([
            ["id": "bonus-1", "type": "bonus_time", "payload": ["minutes": 15], "ts": "2026-11-27T12:34:56.789Z"],
            ["id": "bonus-2", "type": "bonus_time", "payload": ["minutes": 5], "ts": "2026-11-27T12:34:56Z"],
        ])
        XCTAssertEqual(commands.count, 2)
        let grant = try XCTUnwrap(commands.first?.bonusGrant)
        XCTAssertEqual(grant.id, "bonus-1")
        XCTAssertEqual(grant.minutes, 15)
        XCTAssertEqual(grant.issuedAt.timeIntervalSince1970, 1_795_782_896.789, accuracy: 0.0001)
        XCTAssertEqual(commands.last?.bonusGrant?.issuedAt, Date(timeIntervalSince1970: 1_795_782_896))
    }

    func testMalformedBonusCommandsLeaveThePollUsable() async throws {
        // Throwing for a bad payload would also lose the valid rules update. Skipping validation would accept a grant.
        let timestamp = "2026-11-27T12:34:56.789Z"
        let commands = try await pollCommands([
            ["id": "zero", "type": "bonus_time", "payload": ["minutes": 0], "ts": timestamp],
            ["id": "negative", "type": "bonus_time", "payload": ["minutes": -5], "ts": timestamp],
            ["id": "fraction", "type": "bonus_time", "payload": ["minutes": 1.5], "ts": timestamp],
            ["id": "string", "type": "bonus_time", "payload": ["minutes": "15"], "ts": timestamp],
            ["id": "missing-payload", "type": "bonus_time", "ts": timestamp],
            ["id": "invalid-date", "type": "bonus_time", "payload": ["minutes": 15], "ts": "yesterday"],
            ["id": "missing-date", "type": "bonus_time", "payload": ["minutes": 15]],
            ["id": "update", "type": "rules_updated"],
        ])
        XCTAssertEqual(commands.map(\.id), ["zero", "negative", "fraction", "string", "missing-payload",
                                             "invalid-date", "missing-date", "update"])
        XCTAssertTrue(commands.allSatisfy { $0.bonusGrant == nil })
    }

    func testOtherCommandsIgnoreBonusFields() async throws {
        // Decoding every timestamped minutes payload as a grant would misread unrelated commands such as wind_down.
        let commands = try await pollCommands([
            ["id": "wind", "type": "wind_down", "payload": ["minutes": 15], "ts": "2026-11-27T12:34:56.789Z"],
            ["id": "update", "type": "rules_updated", "payload": "ignored", "ts": 0],
        ])
        XCTAssertEqual(commands.map(\.type), ["wind_down", "rules_updated"])
        XCTAssertTrue(commands.allSatisfy { $0.bonusGrant == nil })
    }

    // MARK: - One drain

    func testADrainSyncsOnceAcksEachCommandAndRefusesWhatItCannotDo() async {
        pair()
        StubProtocol.responder = { request in
            if request.url?.path.hasSuffix("/commands") == true {
                return (200, self.json([["id": "c1", "type": "rules_updated"], ["id": "c2", "type": "rules_updated"],
                                        ["id": "c3", "type": "show_reset_code"]]))
            }
            return (200, self.json(["command": [:]]))
        }
        var syncs = 0
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            syncs += 1
            return .consentWithdrawn
        }
        XCTAssertEqual(syncs, 1, "two rules_updated in one drain cost one fetch")
        XCTAssertEqual(result.handled, ["rules_updated", "rules_updated"])
        XCTAssertEqual(result.refused, ["show_reset_code"])

        let poll = StubProtocol.requests.first?.request
        XCTAssertEqual(poll?.url?.path, "/v1/devices/dev-1/commands")
        XCTAssertEqual(poll?.url?.query, "ack=1")
        XCTAssertEqual(poll?.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")

        let acks = ackBodies()
        XCTAssertEqual(acks.count, 3, "every command is acked")
        XCTAssertEqual(acks.map { $0["status"] as? String }, ["ok", "ok", "failed"])
        XCTAssertEqual((acks[2]["detail"] as? [String: String])?["reason"], "not_supported",
                       "the parent sees a reason when a command is unsupported")
        XCTAssertEqual(StubProtocol.requests[3].request.url?.path, "/v1/devices/dev-1/commands/c3/ack")
    }

    func testMalformedBonusIsRefusedWithoutSyncingRules() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "bad", "type": "bonus_time", "payload": ["minutes": 0]]]))
                : (200, self.json([:]))
        }
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            XCTFail("Malformed grants must be refused before fetching rules")
            return .failed("unexpected sync")
        }
        XCTAssertEqual(result.refused, ["bonus_time"])
        XCTAssertEqual(ackBodies().first?["status"] as? String, "failed")
        XCTAssertEqual((ackBodies().first?["detail"] as? [String: String])?["reason"], "invalid_payload")
    }

    #if os(iOS)
    func testATransientRuleFetchLeavesTheBonusAvailableForRedelivery() async throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Cumulative Screen Time requires iOS 17.4") }
        pair()
        let now = ISO8601DateFormatter().string(from: Date())
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "grant", "type": "bonus_time", "ts": now, "payload": ["minutes": 15]]]))
                : (200, self.json([:]))
        }
        let client = CommandClient(session: StubProtocol.session)
        let deferred = await CommandDrainer.drainNow(client: client) { .failed("HTTP 500") }
        XCTAssertTrue(ackBodies().isEmpty)
        XCTAssertTrue(deferred.refused.isEmpty)
        let redelivered = await CommandDrainer.drainNow(client: client) { .consentWithdrawn }
        XCTAssertEqual(redelivered.refused, ["bonus_time"])
        XCTAssertEqual(ackBodies().count, 1)
        XCTAssertEqual((ackBodies().first?["detail"] as? [String: String])?["reason"], "consent_withdrawn")
    }
    #endif

    // #1089 recovery: a Lock must never shield OSRA Kids itself. A force-quit stops background delivery, so
    // the child has to be able to reopen OSRA to let the parent's Unlock through. Phone stays reachable too.
    func testALockKeepsOSRAAndPhoneOpenable() {
        let allowed = ShieldSet.alwaysAllowedBundleIdentifiers
        XCTAssertTrue(allowed.contains("com.osratech.child"))
        XCTAssertTrue(allowed.contains("com.apple.mobilephone"))
        XCTAssertEqual(Set(allowed).count, allowed.count, "a bundle id appears once")
    }

    // Mutant: pass OSRA Kids or drop Phone from the bundle IDs the live category policy resolves to tokens.
    func testCommandShieldOnlyLooksUpTokensForExplicitExemptions() {
        let explicit = ShieldSet.explicitExemptionBundleIdentifiers
        XCTAssertFalse(explicit.contains("com.osratech.child"))
        XCTAssertTrue(explicit.contains("com.apple.mobilephone"))
        let expected = Set(ShieldSet.alwaysAllowedBundleIdentifiers).subtracting(["com.osratech.child"])
        XCTAssertEqual(Set(explicit), expected)
    }

    // #1089: a lock reaches a real Screen Time store, and a store that did not take the policy is acked
    // failed with its reason — the parent sees why the phone did not lock.
    func testALockAndAPauseInternetAckTheStoresOutcome() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "lock"],
                                   ["id": "c2", "type": "pause_internet"],
                                   ["id": "c3", "type": "unlock"]]))
                : (200, self.json([:]))
        }
        let shield = FakeShield(outcomes: [.applied, .failed("shield_not_applied"), .cleared])
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                                   shield: shield) { .notPaired }

        XCTAssertEqual(result.handled, ["lock", "pause_internet", "unlock"])
        XCTAssertEqual(shield.calls, ["shield lock", "shield internet", "unshield lock"])
        let acks = ackBodies()
        XCTAssertEqual(acks.map { $0["status"] as? String }, ["ok", "failed", "ok"])
        XCTAssertEqual((acks[1]["detail"] as? [String: String])?["reason"], "shield_not_applied",
                       "a store that did not take the shield is never a silent success")
        XCTAssertNil(acks[0]["detail"], "a lock that took carries no failure detail")
    }

    // #990. Mutant: acking a command nobody confirmed. `ok` would tell a parent the internet is off while it is
    // on; `failed` would stop the server from offering the command again.
    func testAnUnconfirmedShieldIsNotAcked() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "pause_internet"],
                                   ["id": "c2", "type": "resume_internet"],
                                   ["id": "c3", "type": "lock"]]))
                : (200, self.json([:]))
        }
        let shield = FakeShield(outcomes: [.pending, .pending, .applied])
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                          shield: shield) { .notPaired }

        XCTAssertEqual(shield.calls, ["shield internet", "unshield internet", "shield lock"])
        XCTAssertEqual(ackBodies().count, 1, "only the confirmed lock is acked")
    }

    func testALockWithoutThePhoneExemptionAcksOkWithANote() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "lock"]])) : (200, self.json([:]))
        }
        let shield = FakeShield(outcomes: [.appliedWithNote("phone_exception_missing")])
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                          shield: shield) { .notPaired }

        let ack = ackBodies().first
        XCTAssertEqual(ack?["status"] as? String, "ok", "the lock took, so the parent sees it as locked")
        XCTAssertEqual((ack?["detail"] as? [String: String])?["note"], "phone_exception_missing",
                       "a missing Phone exemption is reported, never hidden behind a plain ok (#1275)")
    }

    func testAFailedSyncIsAckedFailed() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "rules_updated"]])) : (200, self.json([:]))
        }
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .failed("HTTP 500") }
        XCTAssertEqual(ackBodies().first?["status"] as? String, "failed")
    }

    func testAPollAnswering428SyncsSoTheRulesAreCleared() async {
        pair()
        StubProtocol.response = (428, json(["error": "parental_consent_required"]))
        var syncs = 0
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            syncs += 1
            return .consentWithdrawn
        }
        XCTAssertTrue(result.consentWithdrawn)
        XCTAssertEqual(syncs, 1)
    }

    func testAPollAnswering428StopsTheRing() async {
        pair()
        StubProtocol.response = (428, json(["error": "parental_consent_required"]))
        let ring = FakeRingCommands()
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                                   ring: ring) { .consentWithdrawn }
        XCTAssertTrue(result.consentWithdrawn)
        XCTAssertEqual(ring.consentWithdrawalCalls, 1)
    }

    func testConsentRevokedCommandStopsTheRingAndSyncs() async {
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "consent_revoked"]]))
                : (200, self.json([:]))
        }
        let ring = FakeRingCommands()
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                                   ring: ring) { .consentWithdrawn }
        XCTAssertEqual(ring.consentWithdrawalCalls, 1)
        XCTAssertTrue(result.consentWithdrawn)
        XCTAssertEqual(result.handled, ["consent_revoked"])
    }

    func testUnpairedDoesNotPoll() async {
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .notPaired }
        XCTAssertEqual(result, CommandDrainer.Result())
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    // MARK: - The push token

    func testTheTokenIsLowercaseHex() {
        XCTAssertEqual(PushTokenRegistrar.hex(Data([0x00, 0xab, 0xFF, 0x10])), "00abff10")
    }

    func testTheTokenIsUploadedOncePerTokenAndDevice() async throws {
        pair()
        StubProtocol.response = (204, Data())
        let token = String(repeating: "ab", count: 32)
        let first = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(first, .uploaded)
        let upload = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(upload.request.url?.path, "/v1/devices/dev-1/push-token")
        XCTAssertEqual(upload.request.httpMethod, "POST")
        XCTAssertEqual(upload.request.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: upload.body) as? [String: String])?["token"], token)

        let again = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(again, .alreadyUploaded, "iOS hands over the token on every launch; one upload is enough")
        XCTAssertEqual(StubProtocol.requests.count, 1)

        let rotated = await PushTokenRegistrar.register(tokenHex: String(repeating: "cd", count: 32), session: StubProtocol.session)
        XCTAssertEqual(rotated, .uploaded, "a new token is uploaded")
    }

    func testARePairUploadsTheSameTokenAgain() async {
        pair(deviceId: "dev-1")
        StubProtocol.response = (204, Data())
        let token = String(repeating: "ab", count: 32)
        _ = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        // "Re-pair this device" saves the new identity over the old one without clear() (PairingView.pair),
        // so only the device id tells the registrar that this pairing has no token on the server yet.
        pair(deviceId: "dev-2")
        let outcome = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(outcome, .uploaded, "the new device row has no token yet")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/v1/devices/dev-2/push-token")
    }

    func testUnpairingForgetsTheUploadedToken() async {
        pair()
        StubProtocol.response = (204, Data())
        _ = await PushTokenRegistrar.register(tokenHex: String(repeating: "ab", count: 32), session: StubProtocol.session)
        AgentIdentityStore.clear()
        XCTAssertNil(defaults.string(forKey: PushTokenRegistrar.Keys.uploadedToken))
        XCTAssertNil(defaults.string(forKey: PushTokenRegistrar.Keys.uploadedForDevice))
    }

    func testAFailedUploadIsRetriedNextTime() async {
        pair()
        StubProtocol.response = (500, Data())
        let token = String(repeating: "ab", count: 32)
        let failed = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(failed, .failed(500))
        StubProtocol.response = (204, Data())
        let retried = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(retried, .uploaded)
    }

    func testUnpairedDoesNotUpload() async {
        let outcome = await PushTokenRegistrar.register(tokenHex: "ab", session: StubProtocol.session)
        XCTAssertEqual(outcome, .notPaired)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    // MARK: - A token the server cleared (#383)

    private func uploadOnce(_ token: String) async {
        StubProtocol.response = (204, Data())
        let outcome = await PushTokenRegistrar.register(tokenHex: token, session: StubProtocol.session)
        XCTAssertEqual(outcome, .uploaded)
        StubProtocol.reset()
    }

    private func pushTokenPosts() -> [(request: URLRequest, body: Data)] {
        StubProtocol.requests.filter { $0.request.url?.path.hasSuffix("/push-token") == true }
    }

    func testAPollSayingTheServerHoldsNoTokenSendsTheStoredOneAgainOnce() async throws {
        pair()
        let token = String(repeating: "ab", count: 32)
        await uploadOnce(token)
        StubProtocol.headers = ["X-Push-Token": "none"]
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true ? (200, self.json([])) : (204, Data())
        }
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                                   tokenSession: StubProtocol.session) { .consentWithdrawn }
        XCTAssertTrue(result.pushTokenResent)
        let posts = pushTokenPosts()
        XCTAssertEqual(posts.count, 1, "exactly one upload heals the cleared token")
        XCTAssertEqual(posts.first?.request.url?.path, "/v1/devices/dev-1/push-token")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: try XCTUnwrap(posts.first).body) as? [String: String])?["token"], token)
    }

    func testAPollSayingTheTokenIsOnFileSendsNothing() async {
        pair()
        await uploadOnce(String(repeating: "ab", count: 32))
        StubProtocol.headers = ["X-Push-Token": "on-file"]
        StubProtocol.response = (200, json([]))
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                                   tokenSession: StubProtocol.session) { .consentWithdrawn }
        XCTAssertFalse(result.pushTokenResent)
        XCTAssertTrue(pushTokenPosts().isEmpty)
    }

    func testAnOlderServerWithoutTheHeaderChangesNothing() async throws {
        pair()
        StubProtocol.response = (200, json([]))
        let poll = try await CommandClient(session: StubProtocol.session).poll(try XCTUnwrap(AgentIdentityStore.load()))
        XCTAssertTrue(poll.serverHasPushToken)
    }

    func testNothingIsResentWhenNothingWasUploadedForThisPairing() async {
        pair(deviceId: "dev-1")
        await uploadOnce(String(repeating: "ab", count: 32))
        // "Re-pair this device" saves the new identity over the old one; the old row's token is not the new row's.
        pair(deviceId: "dev-2")
        StubProtocol.response = (204, Data())
        let otherRow = await PushTokenRegistrar.resendAfterServerCleared(session: StubProtocol.session)
        XCTAssertEqual(otherRow, .nothingToResend)
        AgentIdentityStore.clear()
        let unpaired = await PushTokenRegistrar.resendAfterServerCleared(session: StubProtocol.session)
        XCTAssertEqual(unpaired, .notPaired)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    // MARK: - Peek and single-command claim (#760 device row)

    func testAPeekPollAddsThePeekQueryItem() async throws {
        pair()
        StubProtocol.response = (200, json([]))
        _ = try await CommandClient(session: StubProtocol.session).poll(try XCTUnwrap(AgentIdentityStore.load()), claim: false)
        let components = URLComponents(url: try XCTUnwrap(StubProtocol.lastRequest?.url), resolvingAgainstBaseURL: false)
        XCTAssertTrue(components?.queryItems?.contains(URLQueryItem(name: "ack", value: "1")) == true)
        XCTAssertTrue(components?.queryItems?.contains(URLQueryItem(name: "peek", value: "1")) == true)
    }

    func testClaimPostsToTheCommandClaimPath() async throws {
        pair()
        StubProtocol.response = (200, json(["command": ["id": "c1", "type": "ring"]]))
        try await CommandClient(session: StubProtocol.session).claim(try XCTUnwrap(AgentIdentityStore.load()), commandId: "c1")
        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/v1/devices/dev-1/commands/c1/claim")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")
    }

    // MARK: - The wake deadline

    func testTheWakeDrainAnswersByTheDeadline() async {
        let start = Date()
        let result = await CommandDrainer.drain(within: 0.2) {
            // Work that ignores cancellation: the answer must not wait for it.
            Thread.sleep(forTimeInterval: 3)
            return CommandDrainer.Result(handled: ["rules_updated"])
        }
        XCTAssertNil(result, "past the deadline the wake answers without the drain")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "iOS allows about 30 s; the drain must not hold the answer")
    }

    func testAFastDrainAnswersWithItsResult() async throws {
        let result = await CommandDrainer.drain(within: 5) { CommandDrainer.Result(refused: ["lock"]) }
        XCTAssertEqual(result?.refused, ["lock"])

        // A new position drains too, but only in the background and never beside another drain.
        // Mutants: drop either half of the guard in `drainOnPosition`, or the count in `drainNow`.
        await positionsNeverDrainSideBySide()
        let onPosition = { (inBackground: Bool) in
            await CommandDrainer.drainOnPosition(inBackground: inBackground) { CommandDrainer.Result(handled: ["lock"]) }
        }
        let behind = await onPosition(true)
        XCTAssertEqual(behind?.handled, ["lock"])
        let inFront = await onPosition(false)
        XCTAssertNil(inFront, "in front the app gets its pushes at once")

        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c1", "type": "rules_updated"]])) : (200, self.json([:]))
        }
        var beside: CommandDrainer.Result?
        let running = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            beside = await onPosition(true)
            return .failed("test")
        }
        XCTAssertEqual(running.handled, ["rules_updated"], "the first drain ran")
        XCTAssertNil(beside, "a second one could apply an older command last")
        let after = await onPosition(true)
        XCTAssertNotNil(after, "and the next position drains again")

        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/OSRAAgentApp.swift")
        let source = try String(contentsOf: app, encoding: .utf8)
        XCTAssertTrue(source.contains("LocationController.fetchCommands = {"), "the app sets it at launch")
        XCTAssertEqual(source.components(separatedBy: "if drained.consentWithdrawn { await").count, 3,
                       "a push and a position both stop location inside the work")
        XCTAssertTrue(source.contains("applicationState == .background"))
    }

    /// Positions close together, a work that outlives the deadline, and a push while a position's work runs.
    /// Mutants: ask and count in two steps; give the place back at the deadline; let `drainNow` refuse beside it.
    private func positionsNeverDrainSideBySide() async {
        let started = Counter()
        let answers = await withTaskGroup(of: Bool.self) { group -> Int in
            for _ in 0..<8 {
                group.addTask {
                    await CommandDrainer.drainOnPosition(inBackground: true) {
                        await started.add()
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        return CommandDrainer.Result()
                    } != nil
                }
            }
            var count = 0
            for await answered in group where answered { count += 1 }
            return count
        }
        let first = await started.value
        XCTAssertEqual(first, 1, "eight positions at once, one drain")
        XCTAssertEqual(answers, 1)

        // The work ignores the cancellation at the deadline: the caller has its answer, the place stays taken.
        let release = Counter()
        let ended = Counter()
        let late = await CommandDrainer.drainOnPosition(inBackground: true, within: 0.05) {
            while await release.value == 0 { await Task.yield() }
            await ended.add()
            return CommandDrainer.Result()
        }
        XCTAssertNil(late)
        let next = { await CommandDrainer.drainOnPosition(inBackground: true) { CommandDrainer.Result() } }
        let whileItRuns = await next()
        XCTAssertNil(whileItRuns, "the first work has not ended")

        // A push that comes meanwhile fetches its command, and its end doesn't give the position's place away.
        pair()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, self.json([["id": "c2", "type": "rules_updated"]])) : (200, self.json([:]))
        }
        let push = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .failed("test") }
        XCTAssertEqual(push.handled, ["rules_updated"], "a later command is not lost")
        let afterThePush = await next()
        XCTAssertNil(afterThePush)

        await release.add()
        var again: CommandDrainer.Result?
        let limit = Date().addingTimeInterval(5)
        while again == nil, Date() < limit {
            again = await next()
            if again == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        XCTAssertNotNil(again, "once the work has ended, the next position asks again")
        let finished = await ended.value
        XCTAssertEqual(finished, 1)
    }

    private actor Counter {
        private(set) var value = 0
        func add() { value += 1 }
    }

    func testTheWakeDeadlineIsUnderIOSsThirtySeconds() {
        XCTAssertLessThan(CommandDrainer.wakeDeadlineSeconds, 30)
    }
}

/// #1089: records the store calls the drain made and replays the outcomes the test asked for, in order.
final class FakeShield: DeviceShielding, @unchecked Sendable {
    private(set) var calls: [String] = []
    private(set) var webContentFlags: [Bool] = []
    private let outcomes: [ShieldOutcome]

    init(outcomes: [ShieldOutcome]) { self.outcomes = outcomes }

    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        calls.append("shield \(set == .lock ? "lock" : "internet")")
        webContentFlags.append(blockAllWebContent)
        return outcomes.count >= calls.count ? outcomes[calls.count - 1] : .applied
    }

    func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        calls.append("unshield \(set == .lock ? "lock" : "internet")")
        return outcomes.count >= calls.count ? outcomes[calls.count - 1] : .cleared
    }
}
