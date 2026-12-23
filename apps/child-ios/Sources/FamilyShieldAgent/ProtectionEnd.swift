import Foundation

/// The server says that protection is off for this child. OSRA then lets go of the phone: every rule, shield, schedule
/// and parent command ends. Only the server's own answer counts, so no network, a 5xx or an unknown reason changes
/// nothing. The pairing stays, so protection can start again; a parent's Lock does not come back by itself.
public enum ProtectionEnd {
    /// The reasons a 428 can carry (`services/api/src/lib/consent.ts`, `marketGate.ts`).
    static let reasons: Set<String> = ["parental_consent_required", "consent_jurisdiction_mismatch",
                                       "not_yet_available", "monitoring_ended"]

    private static let offKey = "protection.offForDevice"
    private static let countKey = "protection.endings"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    public static func isAnswer(status: Int, body: Data?) -> Bool {
        guard status == 428, let body,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let reason = object["error"] as? String else { return false }
        return reasons.contains(reason)
    }

    /// True from the server's answer until a later rule sync succeeds. Kept in the app group, so it survives a restart
    /// and the extensions see it. It names the device: a new pairing starts clean.
    static func isOff(_ identity: AgentIdentity) -> Bool {
        defaults?.string(forKey: offKey) == identity.deviceId
    }

    /// Grows with every end, so work that began before one can tell.
    static var count: Int { defaults?.integer(forKey: countKey) ?? 0 }

    static func resumed() { defaults?.removeObject(forKey: offKey) }

    /// `stopRing: false` in an extension, which never rings.
    static func release(_ identity: AgentIdentity, stopRing: Bool = true) {
        // An answer that belongs to an earlier pairing must not touch this one.
        guard AgentIdentityStore.load() == identity else { return }
        // Counted before anything is cleared: a sync that applies rules at this moment then sees it and clears again.
        defaults?.set(count + 1, forKey: countKey)
        defaults?.set(identity.deviceId, forKey: offKey)
        RuleStore.clear()
        if stopRing { DeviceRevocation.stopRing() }
        DeviceRevocation.clearShields()
    }

    /// Lets go when the answer says so, and says whether it did. For every call made with the device token.
    @discardableResult
    static func handle(status: Int, body: Data?, for identity: AgentIdentity) -> Bool {
        guard isAnswer(status: status, body: body) else { return false }
        release(identity)
        return true
    }
}

/// Asks the server from the activity extension, which iOS runs without the app, so the end does not depend on a push or
/// on somebody opening OSRA Kids.
enum ProtectionCheck {
    /// Its start and its end are the two daily checks of a phone that has no bedtime, routine or limit.
    static let activity = "protectionCheck"
    static let startHour = 3
    static let endHour = 15
    static let seconds: TimeInterval = 8

    static func run(client: RuleSyncClient) async {
        guard let identity = AgentIdentityStore.load() else { return }
        do {
            _ = try await client.fetch(for: identity)
        } catch RuleSyncClient.SyncError.protectionEnded {
            ProtectionEnd.release(identity, stopRing: false)
        } catch {
            // Offline, or a fault on the server: nothing changes. The app itself handles every other answer.
        }
    }

    /// iOS may end the extension as soon as its callback returns, so the callback waits, for a few seconds at most.
    static func runAndWait() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: configuration)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await run(client: RuleSyncClient(session: session))
            done.signal()
        }
        _ = done.wait(timeout: .now() + seconds + 1)
        session.invalidateAndCancel()
    }
}
