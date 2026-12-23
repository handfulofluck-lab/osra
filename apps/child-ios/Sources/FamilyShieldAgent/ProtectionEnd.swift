import Foundation

/// The server says that protection is off for this child. OSRA then lets go of the phone: every rule, shield, schedule
/// and parent command ends. Only a signed-in read of the rules or the commands decides that; a push, a command or the
/// answer to an upload at most makes the phone ask. The pairing stays, so protection can start again; a parent's Lock
/// does not come back by itself.
public enum ProtectionEnd {
    private static let offKey = "protection.offForDevice"
    private static let countKey = "protection.endings"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    public enum Kind: Equatable { case `final`, pause }

    /// The kind of end a 428 carries, or nil when it lacks the server's separate mark. A 428 without the mark (a missing
    /// record, a reason this version does not know) pauses what the phone sends, and lets go of nothing. A kind that is
    /// missing or unknown counts as a pause, which keeps the Screen Time permission.
    static func kind(status: Int, body: Data?) -> Kind? {
        guard status == 428, let body,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object["protectionEnded"] as? Bool == true else { return nil }
        return object["endKind"] as? String == "final" ? .final : .pause
    }

    /// Gives the Screen Time permission back, so that iOS lets the app be removed. The package tests replace it.
    static var giveUpPermission: () -> Void = {
        #if os(iOS)
        ScreenTimeController.giveUpAuthorization()
        #endif
    }

    /// True from the server's answer until a later rule sync succeeds. Kept in the app group, so it survives a restart
    /// and the extensions see it. It names the device: a new pairing starts clean.
    static func isOff(_ identity: AgentIdentity) -> Bool {
        defaults?.string(forKey: offKey) == identity.deviceId
    }

    /// Grows with every end, so work that began before one can tell.
    static var count: Int { defaults?.integer(forKey: countKey) ?? 0 }

    static func resumed() { defaults?.removeObject(forKey: offKey) }

    /// `stopRing: false` in an extension, which never rings, and where the caller stops the ring itself.
    static func release(_ identity: AgentIdentity, kind: Kind, stopRing: Bool = true) {
        // An answer that belongs to an earlier pairing must not touch this one.
        guard AgentIdentityStore.load() == identity else { return }
        // Counted before anything is cleared: a sync that applies rules at this moment then sees it and clears again.
        defaults?.set(count + 1, forKey: countKey)
        defaults?.set(identity.deviceId, forKey: offKey)
        RuleStore.clear()
        if stopRing { DeviceRevocation.stopRing() }
        DeviceRevocation.clearShields()
        // Last: without the permission iOS may refuse to clear the shields.
        if kind == .final { giveUpPermission() }
    }

    /// #2024: a pause of the family's plan that counts (`RuleStore.isLate`) lets go of the phone in the same way, also
    /// when the server's `unlock` never arrives. A ring goes on. False when the answer says no pause. Saved after the
    /// release, which clears the store. Only the first answer of a pause releases, so a later one cannot make a sync
    /// that already has the new rules throw them away.
    static func followPause(_ rules: RuleSet, _ identity: AgentIdentity) -> Bool {
        guard rules.service == "paused" else { return false }
        if !isOff(identity) { release(identity, kind: .pause, stopRing: false) }
        RuleStore.save(rules)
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
            let rules = try await client.fetch(for: identity)
            guard AgentIdentityStore.load() == identity, !RuleStore.isLate(rules) else { return }
            _ = ProtectionEnd.followPause(rules, identity)
        } catch RuleSyncClient.SyncError.protectionEnded(let kind) {
            ProtectionEnd.release(identity, kind: kind, stopRing: false)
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
