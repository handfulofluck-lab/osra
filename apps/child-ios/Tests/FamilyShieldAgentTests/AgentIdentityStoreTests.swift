import XCTest
@testable import FamilyShieldAgent

/// 5.5 PR B (#372): the device token and the HMAC secret go to the `SecretStore` (the Keychain in the
/// app), never to app-group `UserDefaults`, and an older build's plaintext copies move across.
///
/// This SwiftPM test bundle is unsigned, so the simulator Keychain refuses it (errSecMissingEntitlement,
/// -34018). The logic is tested here against an in-memory store; `HostedTests/KeychainTests.swift` runs
/// the real `KeychainSecretStore` inside the signed simulator app, with the shared access group.
final class AgentIdentityStoreTests: XCTestCase {

    private let store = InMemorySecretStore()
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private let identity = AgentIdentity(
        apiBaseURL: URL(string: "https://api.example.invalid")!,
        deviceToken: "device-jwt",
        deviceId: "dev-1",
        childId: "child-1",
        familyId: "fam-1",
        hmacSecret: "hmac-secret"
    )

    override func setUp() {
        super.setUp()
        AgentIdentityStore.secrets = store
        AgentIdentityStore.clear()
    }

    override func tearDown() {
        AgentIdentityStore.clear()
        super.tearDown()
    }

    /// Mutants: keep a missing or old key on the reporter, or call transport without one.
    func testTimeRequestChecksTheCurrentKeyOnEachTap() {
        var reporter = AlertReporter(apiBaseURL: identity.apiBaseURL)
        var requests: [URLRequest] = []
        reporter.transport = { request, done in
            requests.append(request)
            done(201, nil)
        }
        var results: [Bool] = []
        let suite = "request-retry-" + UUID().uuidString
        let timestamps = UserDefaults(suiteName: suite)!
        defer { timestamps.removePersistentDomain(forName: suite) }
        var now = Date()
        func tap() {
            guard ShieldTapPolicy.shouldSendRequest(target: "test", now: now, defaults: timestamps) else { return }
            reporter.reportTimeRequest(minutes: 15, childId: identity.childId) { results.append($0) }
        }
        tap()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(results, [false])
        store.write("test-key", for: AgentIdentityStore.Keys.hmacSecret)
        tap()
        XCTAssertEqual(results, [false], "the throttle window still applies")
        now += ShieldTapPolicy.requestWindow + 1
        tap()
        XCTAssertEqual(requests.count, 1)
        XCTAssertNotNil(requests.first?.value(forHTTPHeaderField: InternalSigner.signatureHeader))
        store.delete(AgentIdentityStore.Keys.hmacSecret)
        now += ShieldTapPolicy.requestWindow + 1
        tap()
        XCTAssertEqual(results, [false, true, false])
        XCTAssertEqual(requests.count, 1)
    }

    /// Mutant: treating an explicit empty key as a valid signing key or falling back to stored credentials.
    func testEmptyInjectedKeyNeverProducesARequest() {
        store.write("test-key", for: AgentIdentityStore.Keys.hmacSecret)
        var reporter = AlertReporter(apiBaseURL: identity.apiBaseURL, hmacSecret: "")
        reporter.transport = { _, _ in XCTFail("unexpected transport") }
        var answer: Bool?
        reporter.reportTimeRequest(minutes: 15, childId: identity.childId) { answer = $0 }
        XCTAssertEqual(answer, false)
        XCTAssertNil(reporter.makeRequest(category: "sos", title: "test", body: "test", childId: identity.childId))
    }

    // MARK: - Where each field goes

    func testSaveKeepsSecretsOutOfUserDefaults() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        XCTAssertEqual(store.read(AgentIdentityStore.Keys.deviceToken), "device-jwt")
        XCTAssertEqual(store.read(AgentIdentityStore.Keys.hmacSecret), "hmac-secret")
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.deviceToken))
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.hmacSecret))
        // The ids stay in the app group, where the extensions read them.
        XCTAssertEqual(defaults.string(forKey: AgentIdentityStore.Keys.childId), "child-1")
        XCTAssertEqual(AgentIdentityStore.load(), identity)
        XCTAssertEqual(AgentIdentityStore.hmacSecret(), "hmac-secret")
        XCTAssertEqual(AlertReporter.pairedHmacSecret(), "hmac-secret")
    }

    // #602: the child's name from pairing survives a relaunch, and unpairing removes it.
    func testTheChildsNameIsKeptAndClearedWithTheIdentity() {
        var named = identity
        named.childName = "Alex"
        XCTAssertTrue(AgentIdentityStore.save(named))
        XCTAssertEqual(AgentIdentityStore.load()?.childName, "Alex")
        XCTAssertTrue(AgentIdentityStore.save(identity), "a save without a name removes an old one")
        XCTAssertNil(AgentIdentityStore.load()?.childName)
        XCTAssertTrue(AgentIdentityStore.save(named))
        AgentIdentityStore.clear()
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.childName))
    }

    func testSaveWithoutHmacSecretRemovesAnOldOne() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        var noSecret = identity
        noSecret.hmacSecret = nil
        XCTAssertTrue(AgentIdentityStore.save(noSecret))
        XCTAssertNil(store.read(AgentIdentityStore.Keys.hmacSecret))
        XCTAssertEqual(AgentIdentityStore.load(), noSecret)
    }

    func testClearRemovesTheSecrets() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        AgentIdentityStore.clear()
        XCTAssertNil(store.read(AgentIdentityStore.Keys.deviceToken))
        XCTAssertNil(store.read(AgentIdentityStore.Keys.hmacSecret))
        XCTAssertNil(AgentIdentityStore.load())
        XCTAssertFalse(AgentIdentityStore.isPaired())
    }

    // MARK: - Secrets left behind by a previous install (5.5 PR C)

    func testOrphanedSecretsAreClearedWhenNoIdentityOwnsThem() {
        // A reinstall: the Keychain kept the secrets, the app group lost the ids.
        store.write("old-jwt", for: AgentIdentityStore.Keys.deviceToken)
        store.write("old-hmac", for: AgentIdentityStore.Keys.hmacSecret)
        XCTAssertTrue(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertNil(store.read(AgentIdentityStore.Keys.deviceToken))
        XCTAssertNil(store.read(AgentIdentityStore.Keys.hmacSecret))
        XCTAssertFalse(AgentIdentityStore.clearOrphanedSecrets(), "nothing left to clear")
    }

    func testAnOrphanedParentPinGoesWithTheOtherSecrets() {
        // ADR-0037: a reinstall must not hand the old PIN to the next pairing.
        store.write("pbkdf2$1$AA==$AA==", for: ParentPinStore.account)
        XCTAssertTrue(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertNil(store.read(ParentPinStore.account))
    }

    func testAPairedPhonesPinIsKept() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        store.write("pbkdf2$1$AA==$AA==", for: ParentPinStore.account)
        XCTAssertFalse(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertNotNil(store.read(ParentPinStore.account))
    }

    func testAPairedPhonesSecretsAreKept() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        XCTAssertFalse(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertEqual(AgentIdentityStore.load(), identity)
    }

    func testAnOlderBuildsPairingIsKeptToo() {
        // Ids and plaintext secrets in UserDefaults, nothing in the Keychain yet: not orphaned.
        writeLegacyIdentity()
        XCTAssertFalse(AgentIdentityStore.clearOrphanedSecrets())
        XCTAssertEqual(AgentIdentityStore.load(), identity)
    }

    // MARK: - Migration from the plaintext keys of older builds

    /// What a build before 5.5 PR B left behind: every field, secrets included, in app-group UserDefaults.
    private func writeLegacyIdentity() {
        defaults.set(identity.apiBaseURL.absoluteString, forKey: AgentIdentityStore.Keys.apiBaseURL)
        defaults.set(identity.childId, forKey: AgentIdentityStore.Keys.childId)
        defaults.set(identity.deviceId, forKey: AgentIdentityStore.Keys.deviceId)
        defaults.set(identity.familyId, forKey: AgentIdentityStore.Keys.familyId)
        defaults.set("device-jwt", forKey: AgentIdentityStore.Keys.deviceToken)
        defaults.set("hmac-secret", forKey: AgentIdentityStore.Keys.hmacSecret)
    }

    func testLoadMigratesLegacySecretsAndDeletesThePlaintext() {
        writeLegacyIdentity()
        XCTAssertEqual(AgentIdentityStore.load(), identity, "a phone paired by an older build stays paired")
        XCTAssertEqual(store.read(AgentIdentityStore.Keys.deviceToken), "device-jwt")
        XCTAssertEqual(store.read(AgentIdentityStore.Keys.hmacSecret), "hmac-secret")
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.deviceToken))
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.hmacSecret))
    }

    func testExtensionReadOfTheSecretAlsoMigrates() {
        // The monitor extension may run before the app opens after an update.
        writeLegacyIdentity()
        XCTAssertEqual(AlertReporter.pairedHmacSecret(), "hmac-secret")
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.hmacSecret))
    }

    func testKeychainValueWinsOverAStalePlaintextCopy() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        defaults.set("stale-secret", forKey: AgentIdentityStore.Keys.hmacSecret)
        XCTAssertEqual(AgentIdentityStore.hmacSecret(), "hmac-secret")
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.hmacSecret))
    }

    func testRefusedKeychainWriteKeepsThePlaintextForTheNextTry() {
        AgentIdentityStore.secrets = RefusingSecretStore()
        writeLegacyIdentity()
        XCTAssertNil(AgentIdentityStore.load())
        XCTAssertEqual(defaults.string(forKey: AgentIdentityStore.Keys.deviceToken), "device-jwt",
                       "nothing is deleted until the Keychain holds it")
        XCTAssertFalse(AgentIdentityStore.save(identity), "a save the Keychain refuses reports failure")
        AgentIdentityStore.secrets = store
    }

    // MARK: - #634 G1: the server lock holds across an upgrade (osra-security#10)

    func testALockedBuildDropsAPairingWithAnotherServer() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        store.write("pbkdf2$1$AA==$AA==", for: ParentPinStore.account)
        let builtIn = URL(string: "https://api.staging.example.invalid")!
        XCTAssertTrue(AgentIdentityStore.clearIfNotBuiltInServer(builtIn))
        XCTAssertNil(AgentIdentityStore.load(), "the old pairing is gone, so the locked pairing screen shows")
        XCTAssertNil(store.read(AgentIdentityStore.Keys.deviceToken))
        XCTAssertNil(store.read(AgentIdentityStore.Keys.hmacSecret))
        XCTAssertNil(defaults.string(forKey: AgentIdentityStore.Keys.apiBaseURL))
        XCTAssertTrue(AgentIdentityStore.clearOrphanedSecrets(), "launch runs this next: the old parent PIN goes too")
        XCTAssertNil(store.read(ParentPinStore.account))
    }

    func testALockedBuildKeepsAPairingWithItsOwnServer() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        for builtIn in ["https://api.example.invalid", "https://API.example.invalid/", "https://api.example.invalid:443"] {
            XCTAssertFalse(AgentIdentityStore.clearIfNotBuiltInServer(URL(string: builtIn)!), builtIn)
            XCTAssertEqual(AgentIdentityStore.load(), identity, builtIn)
        }
    }

    func testABuildWithoutABuiltInServerChangesNothing() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        XCTAssertFalse(AgentIdentityStore.clearIfNotBuiltInServer(nil))
        XCTAssertEqual(AgentIdentityStore.load(), identity)
        AgentIdentityStore.clear()
        XCTAssertFalse(AgentIdentityStore.clearIfNotBuiltInServer(URL(string: "https://api.staging.example.invalid")!),
                       "nothing paired, nothing to clear")
    }

    func testOnlyTheSameServerCountsAsTheSame() {
        let builtIn = URL(string: "https://api.example.invalid")!
        XCTAssertTrue(PairingServerField.sameServer("https://api.example.invalid/", builtIn))
        XCTAssertTrue(PairingServerField.sameServer(" https://Api.Example.invalid ", builtIn))
        XCTAssertFalse(PairingServerField.sameServer("http://api.example.invalid", builtIn), "http is another server")
        XCTAssertFalse(PairingServerField.sameServer("https://api.example.invalid:8443", builtIn))
        XCTAssertFalse(PairingServerField.sameServer("https://api.example.invalid/v2", builtIn))
        XCTAssertFalse(PairingServerField.sameServer("http://192.0.2.5:3000", builtIn))
        XCTAssertFalse(PairingServerField.sameServer("not a url", builtIn))
    }

    func testEveryReaderRefusesAStoredServerThatIsNotTheBuiltInOne() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        XCTAssertNil(AgentIdentityStore.storedServer(builtIn: URL(string: "https://api.staging.example.invalid")!),
                     "before the app clears it, nothing reads the other server")
        XCTAssertEqual(AgentIdentityStore.storedServer(builtIn: URL(string: "https://api.example.invalid")!),
                       identity.apiBaseURL)
        XCTAssertEqual(AgentIdentityStore.storedServer(builtIn: nil), identity.apiBaseURL, "no built-in server: as before")
        AgentIdentityStore.clear()
        XCTAssertNil(AgentIdentityStore.storedServer(builtIn: nil))
    }

    func testTheExtensionsReadTheServerThroughTheLock() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let reporter = try String(contentsOf: root.appendingPathComponent("Sources/FamilyShieldAgent/DeviceActivityMonitor.swift"),
                                  encoding: .utf8)
        XCTAssertTrue(reporter.contains("AgentIdentityStore.storedServer()"), "AlertReporter goes through the lock")
        XCTAssertFalse(reporter.contains("forKey: \"agent.apiBaseURL\""), "no direct read of the stored server")
        for folder in ["Monitor", "ShieldConfiguration", "ShieldAction"] {
            let data = try Data(contentsOf: root.appendingPathComponent("Extensions/\(folder)/Info.plist"))
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            XCTAssertEqual(plist[PairingServerField.infoKey] as? String, "$(OSRA_API_BASE)", folder)
        }
    }

    func testTheAppRunsTheServerLockBeforeTheOrphanSweep() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/OSRAAgentApp.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let lock = try XCTUnwrap(text.range(of: "AgentIdentityStore.clearIfNotBuiltInServer(PairingServerField.builtIn())"))
        let sweep = try XCTUnwrap(text.range(of: "AgentIdentityStore.clearOrphanedSecrets()"))
        XCTAssertLessThan(lock.lowerBound, sweep.lowerBound)
    }

    // MARK: - #691: a new pairing starts clean

    func testANewPairingStartsWithNoLastSyncAndNoOldRules() {
        let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
        defaults.set(Date(timeIntervalSinceNow: -11 * 3600).timeIntervalSince1970, forKey: "rules.syncedAt")
        defaults.set("21:00", forKey: "rules.bedtimeStart")
        defaults.set("00abff10", forKey: "push.uploadedToken")
        defaults.set("dev-1", forKey: "push.uploadedForDevice")
        XCTAssertNotNil(RuleStore.syncedAt(), "an earlier pairing's last sync")
        let next = AgentIdentity(apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "jwt-2",
                                 deviceId: "dev-2", childId: "child-2", familyId: "fam-2", hmacSecret: nil,
                                 childName: "Sara")
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(next))
        XCTAssertNil(RuleStore.syncedAt(), "the Status screen reads Not synced yet")
        XCTAssertNil(RuleStore.bedtimeStart(), "no rules from the earlier pairing")
        XCTAssertNil(defaults.string(forKey: "push.uploadedToken"), "the new device uploads its push token")
        XCTAssertNil(defaults.string(forKey: "push.uploadedForDevice"))
        XCTAssertEqual(AgentIdentityStore.load()?.childName, "Sara", "the name the parent gave is shown")
    }

    func testThePairingScreenSavesThroughTheCleanStart() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent/PairingView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("AgentIdentityStore.saveNewPairing(claimed)"))
        XCTAssertFalse(text.contains("AgentIdentityStore.save(claimed)"))
    }
}

/// The `SecretStore` contract, in memory.
final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]
    func read(_ account: String) -> String? { values[account] }
    func write(_ value: String, for account: String) -> Bool { values[account] = value; return true }
    func delete(_ account: String) { values[account] = nil }
}

/// A store that refuses every write, as a Keychain does when the item cannot be stored.
private struct RefusingSecretStore: SecretStore {
    func read(_ account: String) -> String? { nil }
    func write(_ value: String, for account: String) -> Bool { false }
    func delete(_ account: String) {}
}
