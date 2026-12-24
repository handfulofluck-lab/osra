import FamilyShieldAgent
import Foundation

/// Tells the parent once when a Lock or a bedtime is on and the child's screen isn't covered (roadmap 5.9, #628).
///
/// The time without a cover adds up to two minutes over the whole Lock or bedtime. The server names the computer and
/// writes the words (`lock_screen_missing`); this only says that it happened.
public actor CoverWatch {
    public struct Environment {
        /// The Lock or bedtime that is on, and whether the menu said just now that it covers the screen.
        var cover: () async -> ScreenDesk.Cover?
        var isChildOnScreen: () -> Bool
        var identity: () -> AgentIdentity?
        var send: (Alert, AgentIdentity) async -> SosRules.Outcome
        /// The time counted so far outlives a restart.
        var load: () -> Count?
        var save: (Count?) -> Void
        var now: () -> Date
        var log: (String) -> Void
    }

    public struct Count: Equatable {
        var episode: String
        var missing: TimeInterval
    }

    public struct Alert: Equatable {
        var childId: String
        var deviceId: String
        var episode: String

        var payload: [String: Any] {
            ["childId": childId, "deviceId": deviceId, "category": "tamper", "severity": "warning",
             "title": "The lock screen isn't showing", "body": "OSRA can't show the lock screen on this computer.",
             "metadata": ["type": "lock_screen_missing"],
             // The same for every try and after a restart of the daemon, so the parent gets one alert.
             "dedupeKey": "lock_screen_missing:\(deviceId):\(episode)"]
        }
    }

    static let gap: TimeInterval = 5
    static let limit: TimeInterval = 120
    static let tryAgainAfter: TimeInterval = 60

    private let environment: Environment
    private var episode: String?
    private var missing: TimeInterval = 0
    private var lastLook: Date?
    private var wasMissing = false
    private var raisedFor: String?
    private var waiting: Alert?
    private var lastTry = Date.distantPast

    public init(_ environment: Environment) {
        self.environment = environment
        let count = environment.load()
        episode = count?.episode
        missing = count?.missing ?? 0
    }

    /// For the report to the parent: true until this Lock or bedtime ends.
    public var hasFailed: Bool { missing >= Self.limit }

    public func run() async {
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
        }
    }

    func look() async {
        let cover = await environment.cover()
        let now = environment.now()
        if cover?.episode != episode {
            episode = cover?.episode
            missing = 0
            wasMissing = false
            environment.save(nil)
        }
        let isMissing = cover.map { !$0.isShown } ?? false && environment.isChildOnScreen()
        // Only between two looks that both found nothing, and never the hours the Mac slept.
        if isMissing, wasMissing, let lastLook, case let passed = now.timeIntervalSince(lastLook),
           passed > 0, passed <= 3 * Self.gap {
            missing += passed
            if let episode { environment.save(Count(episode: episode, missing: missing)) }
        }
        // After a restart it goes again, and the server knows it by its key.
        if hasFailed, let episode, raisedFor != episode { raise(episode) }
        wasMissing = isMissing
        lastLook = now
        await sendWaiting(now)
    }

    private func raise(_ episode: String) {
        guard let identity = environment.identity() else { return }
        raisedFor = episode
        environment.log("event=screen_not_covered")
        waiting = Alert(childId: identity.childId, deviceId: identity.deviceId, episode: episode)
        lastTry = .distantPast
    }

    /// It also goes when the Lock is over by the time the Mac is online again, but never for another pairing.
    private func sendWaiting(_ now: Date) async {
        guard let alert = waiting, abs(now.timeIntervalSince(lastTry)) >= Self.tryAgainAfter else { return }
        guard let identity = environment.identity() else { return }
        guard identity.deviceId == alert.deviceId else {
            waiting = nil
            return
        }
        lastTry = now
        let outcome = await environment.send(alert, identity)
        if outcome == .retry { return }
        if waiting == alert { waiting = nil }
        environment.log("event=screen_alert result=\(outcome == .delivered ? "delivered" : "refused")")
    }
}

extension CoverWatch.Environment {
    public static func live(screen: ScreenDesk, log: @escaping (String) -> Void = AgentLog.write) -> CoverWatch.Environment {
        let console = MenuWatch.Environment.live(log: log)
        return CoverWatch.Environment(
            cover: { await screen.cover() },
            isChildOnScreen: { console.childOnScreen() != nil },
            identity: { AgentRuntime.loadIdentity() },
            send: { alert, identity in
                guard let request = SosSender.request(payload: alert.payload, identity: identity),
                      let (data, response) = try? await URLSession.shared.data(for: request) else { return .retry }
                return SosRules.outcome(status: (response as? HTTPURLResponse)?.statusCode, body: data)
            },
            load: { MacAgentState.coverCount() },
            save: { MacAgentState.setCoverCount($0) },
            now: { Date() },
            log: log
        )
    }
}
