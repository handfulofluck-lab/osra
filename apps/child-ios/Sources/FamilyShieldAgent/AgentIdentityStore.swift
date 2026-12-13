import Foundation

/// Reads and writes the paired [AgentIdentity]. The Device-Activity monitor and Shield extensions run
/// in separate processes, so everything here is shared through the app group
/// (`group.com.osratech.child`):
///
/// - the **secrets**, `deviceToken` and `hmacSecret`, are in the Keychain (`secrets`, an access group
///   shared with the extensions; 5.5 PR B, #372);
/// - the **ids**, `apiBaseURL`, `childId`, `deviceId` and `familyId`, stay in the app-group
///   `UserDefaults`, where `AlertReporter` and the extensions read them. They are not secrets.
///
/// Builds before 5.5 PR B kept the two secrets in that `UserDefaults` too, as plaintext. `load()` moves
/// them into the Keychain the first time it finds them there, then deletes the plaintext copies.
public enum AgentIdentityStore {
    /// The final app-group id (decision 2B, #543); `scripts/check-identifiers.py` fails CI on any other.
    public static let suiteName = "group.com.osratech.child"

    /// Where the secrets live. Tests swap in a store without an access group (an unsigned test bundle has
    /// no entitlements); everything else uses the shared Keychain group.
    public static var secrets: SecretStore = KeychainSecretStore()

    enum Keys {
        static let apiBaseURL = "agent.apiBaseURL"
        static let childId = "agent.childId"
        static let hmacSecret = "agent.hmacSecret"
        static let deviceToken = "agent.deviceToken"
        static let deviceId = "agent.deviceId"
        static let familyId = "agent.familyId"
        static let childName = "agent.childName"
    }

    /// Persists the identity and returns true on success, or false if the app group suite is unavailable
    /// (IOS-09) or the Keychain refused a secret. A failed save leaves no half-written identity behind.
    @discardableResult
    public static func save(_ identity: AgentIdentity) -> Bool {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return false
        }
        guard secrets.write(identity.deviceToken, for: Keys.deviceToken) else {
            clear()
            return false
        }
        if let secret = identity.hmacSecret, !secret.isEmpty {
            guard secrets.write(secret, for: Keys.hmacSecret) else {
                clear()
                return false
            }
        } else {
            secrets.delete(Keys.hmacSecret)
        }
        defaults.set(identity.apiBaseURL.absoluteString, forKey: Keys.apiBaseURL)
        defaults.set(identity.childId, forKey: Keys.childId)
        defaults.set(identity.deviceId, forKey: Keys.deviceId)
        defaults.set(identity.familyId, forKey: Keys.familyId)
        if let name = identity.childName { defaults.set(name, forKey: Keys.childName) } else { defaults.removeObject(forKey: Keys.childName) }
        // No plaintext copy of a secret survives a save, whatever an older build left behind.
        defaults.removeObject(forKey: Keys.deviceToken)
        defaults.removeObject(forKey: Keys.hmacSecret)
        return true
    }

    /// #691: a completed pairing starts clean. Rules, the last-sync time and the uploaded push token of an earlier
    /// pairing belong to that pairing, so they go before the new identity is saved; the Status screen then reads
    /// "Not synced yet" until the first sync for this child, never a time carried over from another one.
    @discardableResult
    public static func saveNewPairing(_ identity: AgentIdentity) -> Bool {
        RuleStore.clear()
        PushTokenRegistrar.forget()
        ShieldSet.clearAllStores() // osra-security#93: no earlier pairing's Lock or Pause survives
        return save(identity)
    }

    /// Returns the persisted identity, or nil when the device has not been paired.
    public static func load() -> AgentIdentity? {
        migrateLegacySecrets()
        let defaults = UserDefaults(suiteName: suiteName)
        guard let url = storedServer(),
              let token = secrets.read(Keys.deviceToken), !token.isEmpty,
              let childId = defaults?.string(forKey: Keys.childId), !childId.isEmpty
        else { return nil }
        return AgentIdentity(
            apiBaseURL: url,
            deviceToken: token,
            deviceId: defaults?.string(forKey: Keys.deviceId) ?? "",
            childId: childId,
            familyId: defaults?.string(forKey: Keys.familyId) ?? "",
            hmacSecret: hmacSecret(),
            childName: defaults?.string(forKey: Keys.childName)
        )
    }

    /// Reads only the fields and device credential needed by the signed staging fetch probe.
    /// The host remains responsible for migration and any change to the pairing.
    static func commandFetchProbeIdentity() -> CommandFetchProbe.Identity {
        guard let url = storedServer(), CommandFetchProbe.isStagingServer(url),
              let defaults = UserDefaults(suiteName: suiteName),
              let deviceId = defaults.string(forKey: Keys.deviceId), !deviceId.isEmpty,
              let childId = defaults.string(forKey: Keys.childId), !childId.isEmpty
        else { return .unavailable }
        guard let token = secrets.read(Keys.deviceToken), !token.isEmpty
        else { return .credentialUnavailable }
        return .paired(AgentIdentity(
            apiBaseURL: url,
            deviceToken: token,
            deviceId: deviceId,
            childId: childId,
            familyId: defaults.string(forKey: Keys.familyId) ?? "",
            hmacSecret: nil
        ))
    }

    /// The pairing HMAC secret, if any. Read by `AlertReporter` in the app and the extensions.
    public static func hmacSecret() -> String? {
        migrateLegacySecrets()
        let secret = secrets.read(Keys.hmacSecret)
        return (secret?.isEmpty == false) ? secret : nil
    }

    /// True when a pairing identity exists.
    public static func isPaired() -> Bool { load() != nil }

    /// Clears the identity, the rules synced for it and the record of the uploaded push token (re-pair flow).
    public static func clear() {
        RuleStore.clear()
        PushTokenRegistrar.forget()
        secrets.delete(Keys.deviceToken)
        secrets.delete(Keys.hmacSecret)
        guard let defaults = UserDefaults(suiteName: suiteName) else { return }
        for key in [Keys.apiBaseURL, Keys.childId, Keys.hmacSecret, Keys.deviceToken, Keys.deviceId, Keys.familyId, Keys.childName] {
            defaults.removeObject(forKey: key)
        }
    }

    /// The stored server, or nil when there is none or it is not this build's built-in server (#634 G1). Every
    /// reader goes through it, the extensions included (`AlertReporter`), so after an install over a pairing with
    /// another server nothing is sent there, even before the app is opened and clears it. `builtIn` is read from
    /// the running bundle's Info.plist: each extension carries `OSRAAPIBase` too.
    public static func storedServer(builtIn: URL? = PairingServerField.builtIn()) -> URL? {
        guard let raw = UserDefaults(suiteName: suiteName)?.string(forKey: Keys.apiBaseURL), !raw.isEmpty,
              let url = URL(string: raw)
        else { return nil }
        if let builtIn, !PairingServerField.sameServer(raw, builtIn) { return nil }
        return url
    }

    /// #634 G1 (osra-security#10): the server lock must hold across an upgrade. A build that carries its server
    /// (`PairingServerField.builtIn`) installed over an install paired with another server would otherwise keep
    /// syncing with that one, because the lock only guards the pairing screen. So at launch a pairing with any
    /// other server is cleared, with its rules, and the phone shows the locked pairing screen; the parent sees the
    /// device go unpaired. Returns true when it cleared one. A build without a built-in server changes nothing.
    @discardableResult
    public static func clearIfNotBuiltInServer(_ builtIn: URL?) -> Bool {
        guard let builtIn, let stored = UserDefaults(suiteName: suiteName)?.string(forKey: Keys.apiBaseURL) else {
            return false
        }
        if PairingServerField.sameServer(stored, builtIn) { return false }
        clear()
        return true
    }

    /// Deletes Keychain secrets that no paired identity owns, and returns true when it found some.
    ///
    /// Keychain items survive deleting the app; the app-group `UserDefaults` do not. So after a reinstall
    /// the old device token and HMAC secret are still in the Keychain while the ids are gone. Nothing reads
    /// them (`load()` needs the ids), but they must not linger for a later pairing to inherit (Claude on #378).
    /// The app calls this at launch. Secrets are deleted only when no ids are present, so a paired phone,
    /// including one an older build paired with plaintext secrets, is never touched.
    @discardableResult
    public static func clearOrphanedSecrets() -> Bool {
        let defaults = UserDefaults(suiteName: suiteName)
        let hasIds = defaults?.string(forKey: Keys.apiBaseURL) != nil || defaults?.string(forKey: Keys.childId) != nil
        guard !hasIds else { return false }
        // ADR-0037: the parent PIN hash is in the same Keychain, so a reinstall would hand an old PIN to the next
        // pairing. It goes with the other orphans; the next pairing sets a new one.
        let orphaned = secrets.read(Keys.deviceToken) != nil || secrets.read(Keys.hmacSecret) != nil
            || secrets.read(ParentPinStore.account) != nil
        if orphaned {
            secrets.delete(Keys.deviceToken)
            secrets.delete(Keys.hmacSecret)
            secrets.delete(ParentPinStore.account)
        }
        return orphaned
    }

    /// Moves secrets an older build left in app-group `UserDefaults` into the Keychain. A plaintext copy
    /// is deleted only once the Keychain holds it, so a refused write loses nothing and is retried on the
    /// next read. A secret already in the Keychain wins over a stale plaintext copy, which is just deleted.
    static func migrateLegacySecrets() {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return }
        for key in [Keys.deviceToken, Keys.hmacSecret] {
            guard let legacy = defaults.string(forKey: key) else { continue }
            if legacy.isEmpty || secrets.read(key) != nil || secrets.write(legacy, for: key) {
                defaults.removeObject(forKey: key)
            }
        }
    }
}
