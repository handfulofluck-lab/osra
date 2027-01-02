import CommonCrypto
import Foundation
import Security

/// The parent PIN on the iPhone (ADR-0037, following ADR-0010 to the letter so both platforms behave the same).
/// It gates the "App groups" screen and re-pairing. It is set on the phone at pairing and never leaves it: no PIN
/// or hash exists on the server.
///
/// Same rules and storage format as Android's `ParentPin.kt`: 4-8 digits, not all one digit, not on the weak list;
/// PBKDF2-HMAC-SHA256 at 120,000 iterations with a 16-byte random salt, stored as
/// `pbkdf2$<iterations>$<saltB64>$<hashB64>`; a constant-time compare. Both suites read the same cases from
/// `docs/test-vectors/parent-pin.tsv`.
public enum ParentPin {
    public static let iterations: UInt32 = 120_000
    public static let minLength = 4
    public static let maxLength = 8
    static let keyBytes = 32
    static let saltBytes = 16

    static let weakPins: Set<String> = ["1234", "0000", "1111", "1212", "12345", "123456", "111111", "654321"]

    /// Nil when acceptable, else the refusal Android shows, word for word.
    public static func validationError(_ pin: String) -> String? {
        let normalized = SupportedDigits.normalize(pin)
        if normalized.count < minLength { return L10n.tr("pin_too_short") }
        if normalized.count > maxLength { return L10n.tr("pin_too_long") }
        if !normalized.unicodeScalars.allSatisfy({ 48...57 ~= $0.value }) { return L10n.tr("pin_not_digits") }
        if Set(normalized).count == 1 { return L10n.tr("pin_same_digit") }
        if weakPins.contains(normalized) { return L10n.tr("pin_weak") }
        return nil
    }

    /// Hashes `pin` with a fresh random salt into the storable string.
    public static func hash(_ pin: String) -> String? {
        let normalized = SupportedDigits.normalize(pin)
        var salt = [UInt8](repeating: 0, count: saltBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes, &salt) == errSecSuccess,
              let derived = pbkdf2(normalized, salt: salt, iterations: iterations) else { return nil }
        return "pbkdf2$\(iterations)$\(Data(salt).base64EncodedString())$\(Data(derived).base64EncodedString())"
    }

    /// Constant-time check of `pin` against `stored`; false on any malformed or missing value.
    public static func verify(_ pin: String, stored: String?) -> Bool {
        guard let stored, !stored.isEmpty else { return false }
        let normalized = SupportedDigits.normalize(pin)
        let parts = stored.split(separator: "$", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "pbkdf2", let rounds = UInt32(parts[1]), rounds > 0,
              let salt = Data(base64Encoded: parts[2]), let expected = Data(base64Encoded: parts[3]),
              let actual = pbkdf2(normalized, salt: [UInt8](salt), iterations: rounds) else { return false }
        return constantTimeEquals([UInt8](expected), actual)
    }

    static func pbkdf2(_ pin: String, salt: [UInt8], iterations: UInt32) -> [UInt8]? {
        var derived = [UInt8](repeating: 0, count: keyBytes)
        // The String bridges to a C string; its UTF-8 length is the password length (digits only, so 1 byte each).
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                                          &derived, keyBytes)
        return status == Int32(kCCSuccess) ? derived : nil
    }

    /// Compares every byte whatever the first difference, so the time taken says nothing about the PIN.
    static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

/// After five wrong PINs in a row the gate locks, for 30 s at first and twice as long for each further wrong PIN,
/// up to an hour. Nothing is ever wiped. A correct PIN resets it. Pure, so the tests drive the clock.
///
/// The gate passes `runningClock`, not the date.
public struct PinLockout: Codable, Equatable {
    public static let freeAttempts = 5
    public static let firstDelay: TimeInterval = 30
    public static let maxDelay: TimeInterval = 60 * 60

    public private(set) var failures: Int = 0
    public private(set) var lockedUntil: Date?

    public init() {}

    public func isLocked(now: Date) -> Bool { remaining(now: now) > 0 }

    public func remaining(now: Date) -> TimeInterval {
        guard let lockedUntil else { return 0 }
        return min(delay, max(0, lockedUntil.timeIntervalSince(now)))
    }

    /// More than the whole wait is left only when the phone was restarted, which starts the running clock again (or when
    /// an older version saved a date here). The whole wait then counts from the start of the phone. True when the end
    /// changed: it must be saved, or the old end comes back when the new clock gets near it. The saved end is the
    /// same for every later start, so another restart never shortens the wait. The second absorbs rounding.
    mutating func adjustAfterRestart(now: Date) -> Bool {
        guard let end = lockedUntil, end.timeIntervalSince(now) > delay + 1 else { return false }
        lockedUntil = Date(timeIntervalSinceReferenceDate: delay)
        return true
    }

    private var delay: TimeInterval {
        min(Self.maxDelay, Self.firstDelay * pow(2, Double(max(0, failures - Self.freeAttempts))))
    }

    /// The time since the phone started, sleep included, as a `Date` after the reference date.
    public static func runningClock() -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000)
    }

    public mutating func recordFailure(now: Date) {
        failures += 1
        guard failures >= Self.freeAttempts else { return }
        lockedUntil = now.addingTimeInterval(delay)
    }

    public mutating func recordSuccess() {
        failures = 0
        lockedUntil = nil
    }
}

/// The stored PIN hash (Keychain, through [SecretStore], the same store as the device secrets) and the lockout
/// (app-group defaults). A reinstall clears both: the lockout lives in the container, and the hash is removed as an
/// orphan by `AgentIdentityStore.clearOrphanedSecrets()`.
public enum ParentPinStore {
    static let account = "parentPin"
    static let lockoutKey = "pin.lockout"

    public enum Check: Equatable {
        case ok
        case wrong(attemptsLeft: Int)
        case locked(seconds: Int)
    }

    public static var isConfigured: Bool { !(AgentIdentityStore.secrets.read(account) ?? "").isEmpty }

    /// Stores a validated PIN; false when it is refused or the Keychain refused the write.
    @discardableResult
    public static func set(_ pin: String) -> Bool {
        guard ParentPin.validationError(pin) == nil, let hashed = ParentPin.hash(pin) else { return false }
        guard AgentIdentityStore.secrets.write(hashed, for: account) else { return false }
        saveLockout(PinLockout())
        return true
    }

    /// #1108: stores a hash the server made, then `note` in `noteAccount`. True only when both were written and the
    /// PIN reads back; only then is the wrong-try count cleared. Otherwise the old PIN is put back. The PIN goes
    /// first: if the app ends in between, the same command comes again and writes the same PIN.
    /// The caller has checked the shape (`ParentPinReset`).
    static func setPrehashed(_ hashed: String, thenWrite note: String, for noteAccount: String) -> Bool {
        let secrets = AgentIdentityStore.secrets
        let previous = secrets.read(account)
        // A refused write leaves the item as it was, so there is nothing to put back.
        guard secrets.write(hashed, for: account) else { return false }
        guard secrets.read(account) == hashed, secrets.write(note, for: noteAccount) else {
            if let previous { secrets.write(previous, for: account) } else { secrets.delete(account) }
            return false
        }
        saveLockout(PinLockout())
        return true
    }

    /// Checks `pin`, counting failures; while locked, the PIN is not even compared.
    public static func check(_ pin: String, now: Date = PinLockout.runningClock()) -> Check {
        var lockout = loadLockout()
        if lockout.adjustAfterRestart(now: now) { saveLockout(lockout) }
        if lockout.isLocked(now: now) { return .locked(seconds: Int(lockout.remaining(now: now).rounded(.up))) }
        if ParentPin.verify(pin, stored: AgentIdentityStore.secrets.read(account)) {
            lockout.recordSuccess()
            saveLockout(lockout)
            return .ok
        }
        lockout.recordFailure(now: now)
        saveLockout(lockout)
        if lockout.failures >= PinLockout.freeAttempts {
            PinReports.add(failures: lockout.failures) // the parents hear of it, as from Android
            PinReports.sendSoon()
        }
        if lockout.isLocked(now: now) { return .locked(seconds: Int(lockout.remaining(now: now).rounded(.up))) }
        return .wrong(attemptsLeft: PinLockout.freeAttempts - lockout.failures)
    }

    static func clear() {
        AgentIdentityStore.secrets.delete(account)
        AgentIdentityStore.secrets.delete(ParentPinReset.account)
        defaults?.removeObject(forKey: lockoutKey)
    }

    static func loadLockout() -> PinLockout {
        guard let data = defaults?.data(forKey: lockoutKey),
              let lockout = try? JSONDecoder().decode(PinLockout.self, from: data) else { return PinLockout() }
        return lockout
    }

    static func saveLockout(_ lockout: PinLockout) {
        defaults?.set(try? JSONEncoder().encode(lockout), forKey: lockoutKey)
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }
}

/// The line under the PIN field, for each answer.
public enum PinGateMessage {
    public static func text(for result: ParentPinStore.Check) -> String? {
        switch result {
        case .ok: return nil
        case .wrong(let left): return L10n.tr("pin_wrong", left)
        case .locked(let seconds): return L10n.tr("pin_locked", seconds)
        }
    }
}
