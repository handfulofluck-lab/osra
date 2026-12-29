import Foundation

/// #2100: tells the parent once when "Precise Location" is switched off on this iPhone. Without it the phone shares
/// only a rough position, and alerts for saved places may not come. Same alert type, key and words as on Android
/// (`ApproximateLocation`, `precise_location_off`); the server writes the sentence the parent reads.
///
/// A family that chose the rough position from the start is not told: only a switch from precise to rough counts.
/// While location is off altogether nothing is judged here, because that has its own alert. If it comes back as
/// rough only, this one follows.
enum PreciseLocation {
    static let alertType = "precise_location_off"

    /// What this phone remembers, in the app group so that a restart keeps it. It belongs to one pairing.
    struct State: Codable, Equatable {
        var deviceId: String
        /// The last position setting seen while location was allowed was the precise one.
        var wasPrecise = false
        /// When precise was switched off, in milliseconds, until the server has stored the alert.
        var unsentSince: Int64?
    }

    static let key = "location.precise"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    static func load(deviceId: String) -> State {
        guard let data = defaults?.data(forKey: key), let state = try? JSONDecoder().decode(State.self, from: data),
              state.deviceId == deviceId else { return State(deviceId: deviceId) }
        return state
    }

    static func save(_ state: State) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults?.set(data, forKey: key)
    }

    static func clear() { defaults?.removeObject(forKey: key) }

    /// The state after one look at the setting. An alert that still waits keeps its first time: several switches
    /// without a connection are one alert.
    static func next(_ state: State, grant: LocationGrant, isPrecise: Bool, now: Date) -> State {
        guard grant != .noAccess else { return state }
        var next = state
        if state.wasPrecise && !isPrecise && state.unsentSince == nil {
            next.unsentSince = Int64((now.timeIntervalSince1970 * 1000).rounded())
        }
        next.wasPrecise = isPrecise
        return next
    }

    /// The same key on every try, so the server keeps one alert for one switch.
    static func dedupeKey(deviceId: String, since: Int64) -> String { "\(deviceId)|\(alertType)|\(since)" }

    static func request(_ identity: AgentIdentity, since: Int64) -> URLRequest? {
        AlertReporter(apiBaseURL: identity.apiBaseURL, hmacSecret: identity.hmacSecret).makeRequest(
            category: "tamper", severity: "critical",
            title: "Precise location was switched off",
            body: "This phone now shares only a rough location. Alerts for saved places may not arrive. "
                + "On the phone, turn on precise location for OSRA Kids.",
            childId: identity.childId, metadata: ["type": alertType],
            dedupeKey: dedupeKey(deviceId: identity.deviceId, since: since))
    }
}
