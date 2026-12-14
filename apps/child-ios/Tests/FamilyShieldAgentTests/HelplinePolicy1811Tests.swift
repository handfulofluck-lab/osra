import XCTest
@testable import FamilyShieldAgent

/// #1811: Verifies iPhone Child never blocks synced helpline domains under the regular web filter,
/// while Pause (`pause` on `"osraLock"`) and Pause Internet (`pause_internet` on `"osraPauseInternet"`)
/// block all WebKit websites including helplines (`blockedByFilter = .all()`, zero helpline exemptions),
/// standalone Lock (`lock` on `"osraLock"`) stays identical to `main`, and Phone/OSRA recovery + failure
/// readbacks are preserved across all command and lift orders.
///
/// Mutants:
/// - Skip `HelplinePolicy.excludingHelplines` → `testExcludingHelplinesStripsExactAndSubdomainMatches` fails.
/// - Reintroduce `.all(except: helplineDomains)` on `DeviceShield` → `testDeviceShieldPauseAndPauseInternetDoNotExemptHelplineWebsites` fails.
/// - Widen standalone `lock` to set `blockedByFilter = .all()` → `testCommandDrainerSeparatesLockAndPauseWebFilterAcrossCommandOrders`
///   and `testTwoStoreLiftOrdersAndFreshStandaloneLockAfterCompleteRelease` fail.
/// - Drop `blockedByFilter` readback on `pause`/`pause_internet` or `unshield` → `testDeviceShieldPreservesFailureReadbacksAndPhoneRecovery` fails.
final class HelplinePolicy1811Tests: XCTestCase {

    private let base = URL(string: "https://api.example.invalid")!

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

    private func pair(deviceId: String = "dev-1811") {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: base, deviceToken: "device-jwt", deviceId: deviceId,
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func drain(
        _ commands: [[String: Any]],
        shield: DeviceShielding
    ) async -> (CommandDrainer.Result, [[String: Any]]) {
        let commandsData = json(commands)
        let emptyData = json([:])
        StubProtocol.reset()
        StubProtocol.responder = { request in
            request.url?.path.hasSuffix("/commands") == true
                ? (200, commandsData)
                : (200, emptyData)
        }
        let result = await CommandDrainer.drainNow(
            client: CommandClient(session: StubProtocol.session),
            shield: shield
        ) { .notPaired }
        let acks = StubProtocol.requests
            .filter { $0.request.url?.path.hasSuffix("/ack") == true }
            .compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        return (result, acks)
    }

    func testExcludingHelplinesStripsExactAndSubdomainMatches() {
        let helplines = ["988lifeline.org", "childline.org.uk", "dfwac.ae"]
        let blocked = [
            "988lifeline.org",
            "chat.988lifeline.org",
            "www.childline.org.uk.",
            "not988lifeline.org",
            "thetrevorproject.org",
            "example-bad.com",
        ]
        let filtered = HelplinePolicy.excludingHelplines(blocked, helplines: helplines)
        XCTAssertEqual(filtered, ["not988lifeline.org", "thetrevorproject.org", "example-bad.com"])
    }

    func testDeviceShieldPauseAndPauseInternetDoNotExemptHelplineWebsites() throws {
        // 1. Keep exactly the two existing stores (#1089) and shared lock/pause release routing.
        XCTAssertEqual(ShieldSet.allCases, [.lock, .internet])
        XCTAssertEqual(ShieldSet.lock.rawValue, "osraLock")
        XCTAssertEqual(ShieldSet.internet.rawValue, "osraPauseInternet")
        XCTAssertEqual(CommandAction.forType("pause"), .shield(.lock))
        XCTAssertEqual(CommandAction.forType("resume"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("lock"), .shield(.lock))
        XCTAssertEqual(CommandAction.forType("unlock"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("pause_internet"), .shield(.internet))
        XCTAssertEqual(CommandAction.forType("resume_internet"), .unshield(.internet))

        // 2. Policy decision is separate from store identity: standalone `lock` stays as on `main`.
        XCTAssertFalse(ShieldWebContentPolicy.blocksAllWebContent(commandType: "lock", set: .lock))
        XCTAssertTrue(ShieldWebContentPolicy.blocksAllWebContent(commandType: "pause", set: .lock))
        XCTAssertTrue(ShieldWebContentPolicy.blocksAllWebContent(commandType: "pause_internet", set: .internet))

        let testFile = URL(fileURLWithPath: #filePath)
        let repoChildIos = testFile
            .deletingLastPathComponent() // FamilyShieldAgentTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // child-ios
        let shieldPath = repoChildIos
            .appendingPathComponent("Sources/FamilyShieldAgent/DeviceShield.swift")
        let source = try String(contentsOf: shieldPath, encoding: .utf8)

        // 3. `DeviceShield` applies `blockedByFilter = .all()` with zero helpline exemptions when
        //    `blockAllWebContent` is true, and never exempts helplines from `webDomainCategories`.
        XCTAssertTrue(source.contains("store.shield.webDomainCategories = .all()"))
        XCTAssertTrue(source.contains("store.webContent.blockedByFilter = .all()"))
        XCTAssertTrue(source.contains("if blockAllWebContent {"))
        XCTAssertFalse(source.contains("store.webContent.blockedByFilter = helplineDomains"))
        XCTAssertFalse(source.contains("pauseInternetExceptions"))
        XCTAssertFalse(source.contains("webDomainCategories = .all(except:"))

        // 4. Calls and OSRA Kids recovery remain open.
        XCTAssertTrue(ShieldPolicy.essentialApps.contains("com.apple.mobilephone"))
        XCTAssertTrue(ShieldSet.alwaysAllowedBundleIdentifiers.contains("com.osratech.child"))
        XCTAssertTrue(source.contains("store.shield.applicationCategories = .all(except: exceptions)"))
    }

    func testCommandDrainerSeparatesLockAndPauseWebFilterAcrossCommandOrders() async {
        pair()

        // 1. Standalone `lock` alone preserves `main`: category shields only, no `blockedByFilter`.
        let standalone = InMemoryTwoStoreShield()
        let (_, standaloneAcks) = await drain([["id": "c1", "type": "lock"]], shield: standalone)
        XCTAssertEqual(standaloneAcks.map { $0["status"] as? String }, ["ok"])
        XCTAssertTrue(standalone.lockStore.hasApplicationCategories)
        XCTAssertTrue(standalone.lockStore.hasWebDomainCategories)
        XCTAssertFalse(standalone.lockStore.hasWebContentFilter, "standalone lock must match main")
        XCTAssertFalse(standalone.internetStore.hasAnyShield)

        // 2. Command order A: `lock` then `pause` upgrades `"osraLock"` to block all WebKit content.
        let lockThenPause = InMemoryTwoStoreShield()
        _ = await drain([["id": "c1", "type": "lock"]], shield: lockThenPause)
        XCTAssertFalse(lockThenPause.lockStore.hasWebContentFilter)
        let (_, pauseUpgradeAcks) = await drain([["id": "c2", "type": "pause"]], shield: lockThenPause)
        XCTAssertEqual(pauseUpgradeAcks.map { $0["status"] as? String }, ["ok"])
        XCTAssertTrue(lockThenPause.lockStore.hasWebContentFilter)
        XCTAssertFalse(lockThenPause.internetStore.hasAnyShield)

        // 3. Command order B: `pause` then `lock` preserves active Pause web-filter tightening.
        let pauseThenLock = InMemoryTwoStoreShield()
        _ = await drain([["id": "c1", "type": "pause"]], shield: pauseThenLock)
        XCTAssertTrue(pauseThenLock.lockStore.hasWebContentFilter)
        let (_, lockAfterPauseAcks) = await drain([["id": "c2", "type": "lock"]], shield: pauseThenLock)
        XCTAssertEqual(lockAfterPauseAcks.map { $0["status"] as? String }, ["ok"])
        XCTAssertTrue(pauseThenLock.lockStore.hasWebContentFilter, "lock must not downgrade an active pause")
        XCTAssertFalse(pauseThenLock.internetStore.hasAnyShield)

        // 4. Both command orders for `lock` + `pause_internet` keep `lockStore` without `blockedByFilter`.
        for order in [["lock", "pause_internet"], ["pause_internet", "lock"]] {
            let twoStore = InMemoryTwoStoreShield()
            let cmds = order.enumerated().map { idx, kind -> [String: Any] in ["id": "c\(idx)", "type": kind] }
            let (_, acks) = await drain(cmds, shield: twoStore)
            XCTAssertEqual(acks.map { $0["status"] as? String }, ["ok", "ok"])
            XCTAssertTrue(twoStore.lockStore.hasApplicationCategories)
            XCTAssertTrue(twoStore.lockStore.hasWebDomainCategories)
            XCTAssertFalse(twoStore.lockStore.hasWebContentFilter, "order \(order) must not widen lockStore")
            XCTAssertTrue(twoStore.internetStore.hasApplicationCategories)
            XCTAssertTrue(twoStore.internetStore.hasWebDomainCategories)
            XCTAssertTrue(twoStore.internetStore.hasWebContentFilter)
        }

        // 5. Both command orders for `pause` + `pause_internet` set `blockedByFilter` on both stores.
        for order in [["pause", "pause_internet"], ["pause_internet", "pause"]] {
            let twoStore = InMemoryTwoStoreShield()
            let cmds = order.enumerated().map { idx, kind -> [String: Any] in ["id": "c\(idx)", "type": kind] }
            let (_, acks) = await drain(cmds, shield: twoStore)
            XCTAssertEqual(acks.map { $0["status"] as? String }, ["ok", "ok"])
            XCTAssertTrue(twoStore.lockStore.hasWebContentFilter)
            XCTAssertTrue(twoStore.internetStore.hasWebContentFilter)
        }
    }

    func testTwoStoreLiftOrdersAndFreshStandaloneLockAfterCompleteRelease() async {
        pair()

        // 1. Lift order 1 (`unlock`/`resume` first, then `resume_internet`) on `pause` + `pause_internet`.
        let liftLockFirst = InMemoryTwoStoreShield()
        _ = await drain([
            ["id": "c1", "type": "pause"],
            ["id": "c2", "type": "pause_internet"],
        ], shield: liftLockFirst)
        // #1089 shared release: `unlock` clears the shared `osraLock` store written by `pause`.
        let (_, unlockAcks) = await drain([["id": "c3", "type": "unlock"]], shield: liftLockFirst)
        XCTAssertEqual(unlockAcks.map { $0["status"] as? String }, ["ok"])
        XCTAssertFalse(liftLockFirst.lockStore.hasAnyShield)
        XCTAssertTrue(liftLockFirst.internetStore.hasWebContentFilter, "unlock must not clear pause_internet")
        let (_, resumeNetAcks) = await drain([["id": "c4", "type": "resume_internet"]], shield: liftLockFirst)
        XCTAssertEqual(resumeNetAcks.map { $0["status"] as? String }, ["ok"])
        XCTAssertFalse(liftLockFirst.internetStore.hasAnyShield)

        // Fresh standalone `lock` after complete release has zero leftover `blockedByFilter`.
        let (_, freshLockAcks1) = await drain([["id": "c5", "type": "lock"]], shield: liftLockFirst)
        XCTAssertEqual(freshLockAcks1.map { $0["status"] as? String }, ["ok"])
        XCTAssertTrue(liftLockFirst.lockStore.hasApplicationCategories)
        XCTAssertTrue(liftLockFirst.lockStore.hasWebDomainCategories)
        XCTAssertFalse(liftLockFirst.lockStore.hasWebContentFilter, "fresh standalone lock after pause+unlock must match main")
        XCTAssertFalse(liftLockFirst.internetStore.hasAnyShield)

        // 2. Lift order 2 (`resume_internet` first, then `unlock`) on standalone `lock` + `pause_internet`.
        let liftInternetFirstLock = InMemoryTwoStoreShield()
        _ = await drain([
            ["id": "c1", "type": "lock"],
            ["id": "c2", "type": "pause_internet"],
        ], shield: liftInternetFirstLock)
        _ = await drain([["id": "c3", "type": "resume_internet"]], shield: liftInternetFirstLock)
        XCTAssertFalse(liftInternetFirstLock.internetStore.hasAnyShield)
        XCTAssertTrue(liftInternetFirstLock.lockStore.hasApplicationCategories)
        XCTAssertTrue(liftInternetFirstLock.lockStore.hasWebDomainCategories)
        XCTAssertFalse(liftInternetFirstLock.lockStore.hasWebContentFilter, "standalone lock stays without blockedByFilter after resume_internet")
        _ = await drain([["id": "c4", "type": "unlock"]], shield: liftInternetFirstLock)
        XCTAssertFalse(liftInternetFirstLock.lockStore.hasAnyShield)

        // 3. Lift order 2 (`resume_internet` first, then `resume`) on `pause` + `pause_internet`,
        //    followed by a fresh standalone `lock`.
        let liftInternetFirstPause = InMemoryTwoStoreShield()
        _ = await drain([
            ["id": "c1", "type": "pause"],
            ["id": "c2", "type": "pause_internet"],
        ], shield: liftInternetFirstPause)
        _ = await drain([["id": "c3", "type": "resume_internet"]], shield: liftInternetFirstPause)
        XCTAssertFalse(liftInternetFirstPause.internetStore.hasAnyShield)
        XCTAssertTrue(liftInternetFirstPause.lockStore.hasWebContentFilter, "pause keeps blockedByFilter until resume/unlock")
        _ = await drain([["id": "c4", "type": "resume"]], shield: liftInternetFirstPause)
        XCTAssertFalse(liftInternetFirstPause.lockStore.hasAnyShield)

        let (_, freshLockAcks2) = await drain([["id": "c5", "type": "lock"]], shield: liftInternetFirstPause)
        XCTAssertEqual(freshLockAcks2.map { $0["status"] as? String }, ["ok"])
        XCTAssertTrue(liftInternetFirstPause.lockStore.hasApplicationCategories)
        XCTAssertTrue(liftInternetFirstPause.lockStore.hasWebDomainCategories)
        XCTAssertFalse(liftInternetFirstPause.lockStore.hasWebContentFilter, "fresh standalone lock after complete release must match main")
    }

    func testDeviceShieldPreservesFailureReadbacksAndPhoneRecovery() async {
        pair()

        // 1. If `blockedByFilter` fails to take, `pause` and `pause_internet` fail closed with
        //    `shield_not_applied`, while standalone `lock` still succeeds (as on `main`).
        let webWriteFail = InMemoryTwoStoreShield()
        webWriteFail.lockStore.failWebContentWrite = true
        webWriteFail.internetStore.failWebContentWrite = true
        let (_, writeFailAcks) = await drain([
            ["id": "c1", "type": "lock"],
            ["id": "c2", "type": "pause"],
            ["id": "c3", "type": "pause_internet"],
        ], shield: webWriteFail)
        XCTAssertEqual(writeFailAcks.map { $0["status"] as? String }, ["ok", "failed", "failed"])
        XCTAssertNil(writeFailAcks[0]["detail"])
        XCTAssertEqual((writeFailAcks[1]["detail"] as? [String: String])?["reason"], "shield_not_applied")
        XCTAssertEqual((writeFailAcks[2]["detail"] as? [String: String])?["reason"], "shield_not_applied")

        // 2. If category shields fail to take, standalone `lock` still fails with `shield_not_applied`.
        let catWriteFail = InMemoryTwoStoreShield()
        catWriteFail.lockStore.failCategoryWrite = true
        let (_, catFailAcks) = await drain([["id": "c1", "type": "lock"]], shield: catWriteFail)
        XCTAssertEqual(catFailAcks.map { $0["status"] as? String }, ["failed"])
        XCTAssertEqual((catFailAcks[0]["detail"] as? [String: String])?["reason"], "shield_not_applied")

        // 3. If `blockedByFilter` fails to clear on unshield, both `.lock` (after `pause`) and `.internet`
        //    return `shield_still_applied` and keep the 24h failsafe armed (`failsafeStopped` stays empty).
        let clearFail = InMemoryTwoStoreShield()
        _ = await drain([
            ["id": "c1", "type": "pause"],
            ["id": "c2", "type": "pause_internet"],
        ], shield: clearFail)
        clearFail.lockStore.failWebContentClear = true
        clearFail.internetStore.failWebContentClear = true
        let (_, clearFailAcks) = await drain([
            ["id": "c3", "type": "resume"],
            ["id": "c4", "type": "resume_internet"],
        ], shield: clearFail)
        XCTAssertEqual(clearFailAcks.map { $0["status"] as? String }, ["failed", "failed"])
        XCTAssertEqual((clearFailAcks[0]["detail"] as? [String: String])?["reason"], "shield_still_applied")
        XCTAssertEqual((clearFailAcks[1]["detail"] as? [String: String])?["reason"], "shield_still_applied")
        XCTAssertTrue(clearFail.failsafeStopped.isEmpty, "failed clear must keep 24h failsafe running")

        // 4. Missing Phone exemption still surfaces `phone_exception_missing` on all three shield commands,
        //    and Phone + OSRA Kids stay in the exemption lists.
        let phoneNoteShield = InMemoryTwoStoreShield(phoneMissing: true)
        let (_, noteAcks) = await drain([
            ["id": "c1", "type": "lock"],
            ["id": "c2", "type": "pause"],
            ["id": "c3", "type": "pause_internet"],
        ], shield: phoneNoteShield)
        XCTAssertEqual(noteAcks.map { $0["status"] as? String }, ["ok", "ok", "ok"])
        for ack in noteAcks {
            XCTAssertEqual((ack["detail"] as? [String: String])?["note"], "phone_exception_missing")
        }
        XCTAssertTrue(ShieldSet.alwaysAllowedBundleIdentifiers.contains("com.osratech.child"))
        XCTAssertTrue(ShieldSet.explicitExemptionBundleIdentifiers.contains("com.apple.mobilephone"))
    }

    func testBlocklistHelplinePackDecodesOnlyHelplines() throws {
        let json = """
        {
          "version": 2,
          "updatedAt": "2026-12-13T00:00:00.000Z",
          "categories": [{"category": "lgbt", "domains": ["thetrevorproject.org"]}],
          "helplines": [
            {"id": "988lifeline", "name": "988", "topic": "crisis", "domains": ["988lifeline.org"]},
            {"id": "childline_uk", "name": "Childline", "topic": "abuse", "domains": ["childline.org.uk"]}
          ]
        }
        """
        let pack = try JSONDecoder().decode(BlocklistHelplinePack.self, from: Data(json.utf8))
        XCTAssertEqual(pack.allDomains, ["988lifeline.org", "childline.org.uk"])
    }
}

private final class InMemoryShieldStore: ShieldStoreHandling {
    var hasApplicationCategories = false
    var hasWebDomainCategories = false
    var hasWebContentFilter = false
    var failCategoryWrite = false
    var failWebContentWrite = false
    var failWebContentClear = false

    var hasAnyShield: Bool {
        hasApplicationCategories || hasWebDomainCategories || hasWebContentFilter
    }

    func applyCategoryShields() {
        if !failCategoryWrite {
            hasApplicationCategories = true
            hasWebDomainCategories = true
        }
    }

    func applyBlockAllWebContent() {
        if !failWebContentWrite {
            hasWebContentFilter = true
        }
    }

    func clearAllSettings() {
        hasApplicationCategories = false
        hasWebDomainCategories = false
        if !failWebContentClear {
            hasWebContentFilter = false
        }
    }
}

private final class InMemoryTwoStoreShield: DeviceShielding, @unchecked Sendable {
    let lockStore = InMemoryShieldStore()
    let internetStore = InMemoryShieldStore()
    private(set) var failsafeStopped: [ShieldSet] = []
    private let phoneMissing: Bool

    init(phoneMissing: Bool = false) {
        self.phoneMissing = phoneMissing
    }

    private func store(for set: ShieldSet) -> InMemoryShieldStore {
        switch set {
        case .lock: return lockStore
        case .internet: return internetStore
        }
    }

    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        LiveDeviceShield.applyShield(
            to: store(for: set),
            blockAllWebContent: blockAllWebContent,
            phoneMissing: phoneMissing
        )
    }

    func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        LiveDeviceShield.clearShield(from: store(for: set)) {
            self.failsafeStopped.append(set)
        }
    }
}
