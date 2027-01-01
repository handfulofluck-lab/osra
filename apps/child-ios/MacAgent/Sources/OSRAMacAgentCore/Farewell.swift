import FamilyShieldAgent
import Foundation

/// `osra-agent removed`: what this Mac still has to say while OSRA is being removed (#628).
///
/// The remove package calls it after the web filter is gone and before the pairing's keys are deleted. The daemon is
/// stopped by then, so nobody else sends. An SOS that still waits is tried a last time, and the parent hears that the
/// protection on this computer has ended. The removal never waits longer than `limit` and one last answer.
struct Farewell {
    var identity: () -> AgentIdentity?
    var presses: () -> [SosPress]
    var sendSos: (SosPress, AgentIdentity) async -> SosRules.Outcome
    var sendAlert: ([String: Any], AgentIdentity) async -> SosRules.Outcome
    var now: () -> Date
    var moment: () -> SosMoment?
    /// Seconds that only go forward.
    var uptime: () -> TimeInterval
    var sleep: (TimeInterval) async -> Void
    var log: (String) -> Void

    /// macOS may close every connection for a moment when the filter goes, so one failed try is not the end.
    static let limit: TimeInterval = 20
    static let gap: TimeInterval = 2

    /// False when an SOS was waiting and nobody got it.
    func say() async -> Bool {
        let waiting = presses().filter { $0.stage.isOpen && $0.age(now: now(), moment: moment()) < SosRules.giveUpAfter }
        guard let identity = self.identity() else {
            log("event=removed reason=not_paired sos=\(waiting.count)")
            return waiting.isEmpty
        }
        // Never one family's SOS with another pairing.
        let ours = waiting.filter { $0.deviceId == identity.deviceId && $0.childId == identity.childId }
        let end = uptime() + Self.limit
        // Side by side, so that no answer is waited for twice.
        async let alert = tried(until: end) { await sendAlert(Self.payload(identity), identity) }
        let lost = await withTaskGroup(of: Bool.self) { group in
            for press in ours {
                group.addTask { await tried(until: end) { await sendSos(press, identity) } == .delivered }
            }
            return await group.reduce(0) { $0 + ($1 ? 0 : 1) }
        }
        let heard = await alert == .delivered
        log("event=removed alert=\(heard ? "delivered" : "lost") sos=\(ours.count) sos_lost=\(lost)")
        return lost == 0 && ours.count == waiting.count
    }

    private func tried(until end: TimeInterval, _ send: () async -> SosRules.Outcome) async -> SosRules.Outcome {
        while true {
            let outcome = await send()
            guard outcome == .retry, uptime() + Self.gap < end else { return outcome }
            await sleep(Self.gap)
        }
    }

    /// The server names the computer and writes the words. One key for each pairing, so the parent gets one alert.
    static func payload(_ identity: AgentIdentity) -> [String: Any] {
        ["childId": identity.childId, "deviceId": identity.deviceId, "category": "tamper", "severity": "critical",
         "title": "OSRA was removed", "body": "OSRA was removed from this computer.",
         "metadata": ["type": "computer_removed"], "dedupeKey": "computer_removed:\(identity.deviceId)"]
    }

    static func live() -> Farewell {
        Farewell(
            identity: { AgentRuntime.loadIdentity() },
            presses: { SosStore().load() },
            sendSos: { await SosSender.send($0, identity: $1) },
            sendAlert: { await SosSender.send(payload: $0, identity: $1) },
            now: { Date() },
            moment: { .now() },
            uptime: { ProcessInfo.processInfo.systemUptime },
            sleep: { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
            log: AgentLog.write
        )
    }
}
