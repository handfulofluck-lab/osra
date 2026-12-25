import FamilyShieldAgent
import Foundation

/// Tells the parent once when a Lock or a bedtime is on and the child's screen isn't covered (roadmap 5.9, #628).
///
/// The time without a cover adds up to two minutes over the whole Lock or bedtime. The server names the computer and
/// writes the words (`lock_screen_missing`); this only says that it happened.
public actor CoverWatch {
    public struct Environment {
        /// The Lock or bedtime that is on, and whether the menu covers the screen.
        var cover: () async -> ScreenDesk.Cover?
        var isChildOnScreen: () -> Bool
        var identity: () -> AgentIdentity?
        var send: (Alert, AgentIdentity) async -> SosRules.Outcome
        /// The time counted so far outlives a restart.
        var load: () -> Count?
        var save: (Count?) -> Void
        /// So do the alerts that the server hasn't answered.
        var loadAlerts: () -> [Alert]
        var saveAlerts: ([Alert]) -> Void
        var now: () -> Date
        /// Counts sleep too, and a changed date can't move it.
        var moment: () -> SosMoment?
        var log: (String) -> Void
    }

    public struct Count: Equatable {
        var episode: String
        var missing: TimeInterval
    }

    public struct Alert: Codable, Equatable {
        var childId: String
        var deviceId: String
        var episode: String
        /// When the two minutes were up. An alert stored by an older version has none.
        var moment: SosMoment?

        /// `waitedMs` lets the server say when it was, as for an SOS. It is left out after a restart of the Mac.
        func payload(moment current: SosMoment?) -> [String: Any] {
            var metadata = ["type": "lock_screen_missing"]
            if let moment, let waited = current?.since(moment) {
                metadata["waitedMs"] = String(Int64((waited * 1000).rounded()))
            }
            return ["childId": childId, "deviceId": deviceId, "category": "tamper", "severity": "warning",
                    "title": "The lock screen isn't showing", "body": "OSRA can't show the lock screen on this computer.",
                    "metadata": metadata,
                    // The same for every try and after a restart of the daemon, so the parent gets one alert.
                    "dedupeKey": "lock_screen_missing:\(deviceId):\(episode)"]
        }
    }

    /// Between two looks: every second while a Lock or bedtime is on.
    static let gap: TimeInterval = 1
    static let idleGap: TimeInterval = 5
    /// A longer time between two looks is one in which the Mac slept.
    static let longestGap: TimeInterval = 15
    static let limit: TimeInterval = 120
    static let tryAgainAfter: TimeInterval = 60

    private let environment: Environment
    private var episode: String?
    private var missing: TimeInterval = 0
    private var lastLook: Date?
    private var raisedFor: String?
    private var waiting: [Alert]
    private var lastTry = Date.distantPast

    public init(_ environment: Environment) {
        self.environment = environment
        let count = environment.load()
        episode = count?.episode
        missing = count?.missing ?? 0
        waiting = environment.loadAlerts()
    }

    /// For the report to the parent: true until this Lock or bedtime ends.
    public var hasFailed: Bool { missing >= Self.limit }

    public func run() async {
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(nanoseconds: UInt64((episode == nil ? Self.idleGap : Self.gap) * 1_000_000_000))
        }
    }

    func look() async {
        let cover = await environment.cover()
        let now = environment.now()
        if cover?.episode != episode {
            episode = cover?.episode
            missing = 0
            lastLook = nil
            environment.save(nil)
        }
        let isMissing = cover.map { !$0.isShown } ?? false && environment.isChildOnScreen()
        // All the time since the last look, also when the cover was there then. Never the hours the Mac slept.
        if isMissing, !hasFailed, let lastLook, case let passed = now.timeIntervalSince(lastLook),
           passed > 0, passed <= Self.longestGap {
            missing += passed
            if let episode { environment.save(Count(episode: episode, missing: missing)) }
        }
        // After a restart it goes again, and the server knows it by its key.
        if hasFailed, let episode, raisedFor != episode { raise(episode) }
        lastLook = now
        await sendWaiting(now)
    }

    private func raise(_ episode: String) {
        guard let identity = environment.identity() else { return }
        raisedFor = episode
        environment.log("event=screen_not_covered")
        // One that waits since before a restart of the daemon keeps its own time.
        if !waiting.contains(where: { $0.deviceId == identity.deviceId && $0.episode == episode }) {
            keep(waiting + [Alert(childId: identity.childId, deviceId: identity.deviceId, episode: episode,
                                  moment: environment.moment())])
        }
        lastTry = .distantPast
    }

    private func keep(_ alerts: [Alert]) {
        waiting = alerts
        environment.saveAlerts(alerts)
    }

    /// It also goes when the Lock is over by the time the Mac is online again, but never for another pairing.
    private func sendWaiting(_ now: Date) async {
        guard !waiting.isEmpty, abs(now.timeIntervalSince(lastTry)) >= Self.tryAgainAfter,
              let identity = environment.identity() else { return }
        if waiting.contains(where: { $0.deviceId != identity.deviceId }) {
            keep(waiting.filter { $0.deviceId == identity.deviceId })
        }
        lastTry = now
        for alert in waiting {
            let outcome = await environment.send(alert, identity)
            if outcome == .retry { return }
            keep(waiting.filter { $0 != alert })
            environment.log("event=screen_alert result=\(outcome == .delivered ? "delivered" : "refused")")
        }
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
                guard let request = SosSender.request(payload: alert.payload(moment: .now()), identity: identity),
                      let (data, response) = try? await URLSession.shared.data(for: request) else { return .retry }
                return SosRules.outcome(status: (response as? HTTPURLResponse)?.statusCode, body: data)
            },
            load: { MacAgentState.coverCount() },
            save: { MacAgentState.setCoverCount($0) },
            loadAlerts: { MacAgentState.coverAlerts() },
            saveAlerts: { MacAgentState.setCoverAlerts($0) },
            now: { Date() },
            moment: { .now() },
            log: log
        )
    }
}
