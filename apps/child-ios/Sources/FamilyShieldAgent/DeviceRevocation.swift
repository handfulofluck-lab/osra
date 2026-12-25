import Foundation

/// #690: when the parent removes this phone, every call made with its device token answers
/// `401 {"error":"device_revoked"}` (`services/api/src/middleware/sessionGuard.ts`). The phone then leaves the
/// paired state: the pairing, its rules, the shields they applied, the unsent location and the parent PIN all go,
/// and the app shows the pairing screen. Only that explicit answer counts, so any other 401 (an alert's HMAC, a
/// proxy) never unpairs a phone.
///
/// A removal is confirmed twice before the phone lets go, because one wrong answer would end the protection until
/// a parent pairs again. The first answer may come from any route and only starts a clock. The second must come
/// from the rules route, at least [confirmAfter] later. Any answer that shows the server still knows the phone, in
/// between, starts again from nothing. The clock is stored, so a restart neither loses nor shortens it.
public enum DeviceRevocation {
    /// True only for the server's `device_revoked` answer.
    public static func isRevoked(status: Int, body: Data?) -> Bool {
        guard status == 401, let body,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        return object["error"] as? String == "device_revoked"
    }

    /// Which route answered: only the rules route can confirm a removal.
    public enum Route { case rules, other }

    /// Two answers at least this far apart, as on Android (`UnlinkPolicy`).
    public static let confirmAfter: TimeInterval = 60
    /// A first answer older than this no longer counts. Android uses ten minutes, but it polls all the time; an
    /// iPhone may ask the server only when the child opens the app, and would then never let go.
    public static let staleAfter: TimeInterval = 24 * 60 * 60

    /// The clock; the tests replace it.
    public static var now: () -> Date = { Date() }

    private enum Keys {
        static let firstAnswerAt = "removal.firstAnswerAt"
        static let deviceId = "removal.deviceId"
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// How old the first answer for this device is, or nil when none counts.
    private static func pendingAge(_ deviceId: String) -> TimeInterval? {
        guard let defaults, defaults.string(forKey: Keys.deviceId) == deviceId,
              let first = defaults.object(forKey: Keys.firstAnswerAt) as? Date else { return nil }
        let age = now().timeIntervalSince(first)
        return (0...staleAfter).contains(age) ? age : nil // a clock that was set back starts again
    }

    static func forgetPending() {
        defaults?.removeObject(forKey: Keys.firstAnswerAt)
        defaults?.removeObject(forKey: Keys.deviceId)
    }

    /// Notes one answer to a call made with this device's token. True when it confirms the removal; the caller
    /// then unpairs.
    static func confirms(status: Int, body: Data?, from route: Route, deviceId: String) -> Bool {
        guard isRevoked(status: status, body: body) else {
            // 428 (consent withdrawn) also comes from behind the check that the device exists.
            if (200..<300).contains(status) || status == 428 { forgetPending() }
            return false
        }
        guard let age = pendingAge(deviceId) else {
            defaults?.set(now(), forKey: Keys.firstAnswerAt)
            defaults?.set(deviceId, forKey: Keys.deviceId)
            return false
        }
        return route == .rules && age >= confirmAfter
    }

    /// How long until the rules route may confirm a removal; nil when no first answer waits.
    public static func secondsUntilDue() -> TimeInterval? {
        guard let identity = AgentIdentityStore.load(), let age = pendingAge(identity.deviceId) else { return nil }
        return max(0, confirmAfter - age)
    }

    /// Asks the rules route when a first answer is old enough, and unpairs when it says the same.
    public static func confirmIfDue(session: URLSession = .shared) async {
        guard secondsUntilDue() == 0, let identity = AgentIdentityStore.load() else { return }
        do {
            _ = try await RuleSyncClient(session: session).fetch(for: identity)
        } catch RuleSyncClient.SyncError.deviceRevoked {
            if AgentIdentityStore.load() == identity { unpair() }
        } catch {
            // No connection or another answer: the next call asks again.
        }
    }

    /// While the app stays open it asks the second time by itself, so nobody has to open it again. Returns at once
    /// when no first answer waits.
    static func confirmWhileOpen(session: URLSession = .shared,
                                 sleep: (TimeInterval) async throws -> Void = {
                                     try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
                                 }) async {
        guard let wait = secondsUntilDue() else { return }
        do { try await sleep(wait + 1) } catch { return }
        await confirmIfDue(session: session)
    }

    /// Lifts the shields the removed family's rules applied. The app's default reaches ManagedSettings; the
    /// package tests replace it.
    public static var clearShields: () -> Void = {
        #if os(iOS)
        ScreenTimeController().clearRules()
        #endif
    }

    public static var stopRing: () -> Void = {
        Task { await RingController.shared.stopForUnpair() }
    }

    /// Leaves the paired state. The orphan sweep runs after the clear, so the parent PIN goes too and the next
    /// pairing sets a new one.
    public static func unpair() {
        forgetPending()
        stopRing()
        AgentIdentityStore.clear()
        LocationBuffer.clear()
        AgentIdentityStore.clearOrphanedSecrets()
        clearShields()
        ShieldSet.clearAllStores()
    }

    /// Notes the answer of a route that is not the rules route, and says whether the phone was unpaired. One such
    /// answer never unpairs, so this is false; [confirmIfDue] or the next rule sync decides.
    @discardableResult
    public static func handle(status: Int, body: Data?) -> Bool {
        guard let identity = AgentIdentityStore.load() else { return false }
        return confirms(status: status, body: body, from: .other, deviceId: identity.deviceId)
    }
}
