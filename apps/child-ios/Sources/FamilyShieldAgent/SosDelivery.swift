import CoreLocation
import Foundation

/// #2030: the rules of an iPhone SOS, on the contract the Android agent already uses (`sos/SosDeliveryPolicy.kt`,
/// `sos/SosLocationPolicy.kt`): `POST /v1/alerts/internal` with category `sos`. Pure, so the macOS suite holds them.
public enum SosDeliveryPolicy {
    /// Seconds between the press and the send, with Cancel on screen (Android `DEFAULT_COUNTDOWN_MS`).
    public static let countdownSeconds = 5

    /// A press older than this whose countdown has not ended was frozen by iOS. It goes out at once when the app runs
    /// again, with the time of the tap: a lost SOS is worse than a false alarm (Ahmed, 23 Dec). A shorter hiccup only
    /// finishes its countdown, so the child can still cancel.
    public static let frozenAfter: TimeInterval = 30

    /// Android's `PERSISTENT_GIVE_UP_AFTER_MS` (#1507): after a day the SOS is no longer tried.
    public static let giveUpAfter: TimeInterval = 24 * 60 * 60

    /// Once the SOS is this old, the tries come every `slowDelay` instead of every minute (Android's values).
    static let freshWindow: TimeInterval = 30 * 60
    static let slowDelay: TimeInterval = 5 * 60
    private static let earlyDelays: [TimeInterval] = [2, 4, 10, 20, 40]
    private static let steadyDelay: TimeInterval = 60

    public enum Outcome: Equatable { case delivered, retry, refused }

    /// What one answer means. **Only the server's own stored alert counts as delivered**: a 200 or 201 that carries
    /// `alert.id`. A 200 from anything else (a hotel Wi-Fi page) is not an acknowledgement, so the SOS is tried again;
    /// the dedupe key makes a second copy harmless. 401, 403, 408, 429 and 5xx are tried again, as on Android; any
    /// other 4xx is the server's refusal, and repeating the same alert cannot change it.
    public static func outcome(status: Int?, body: Data?) -> Outcome {
        guard let status else { return .retry }
        switch status {
        case 200, 201: return storedAlert(body) ? .delivered : .retry
        case 401, 403, 408, 429: return .retry
        case 400..<500: return .refused
        default: return .retry
        }
    }

    private static func storedAlert(_ body: Data?) -> Bool {
        guard let body, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let alert = object["alert"] as? [String: Any], let id = alert["id"] as? String else { return false }
        return !id.isEmpty
    }

    /// The gap before the next try. `jitter` is in -1...1 and moves the longer gaps by up to 20 %, so phones that
    /// lost the same outage do not come back in step.
    public static func delay(afterAttempts attempts: Int, age: TimeInterval, jitter: Double = 0) -> TimeInterval {
        let index = max(0, attempts - 1)
        if age < freshWindow, index < 2 { return earlyDelays[index] }
        let base = age >= freshWindow ? slowDelay : (index < earlyDelays.count ? earlyDelays[index] : steadyDelay)
        return base * (1 + 0.2 * min(1, max(-1, jitter)))
    }

    /// How old an SOS is for the limits on the phone. The count since the phone started decides, not the date: a date
    /// that is corrected by days must not end an SOS that is minutes old. Only a count that went back, after a restart,
    /// leaves it to the date. After a restart the count can also have passed the old one: it then gives less than the
    /// real age, so an old SOS may still be sent. A lost one would be worse.
    static func age(now: Date, pressedAt: Date, clock: SosClock?, tapClock: SosClock?) -> TimeInterval {
        guard let clock, let tapClock, clock.ticks >= tapClock.ticks else { return now.timeIntervalSince(pressedAt) }
        return clock.ticks - tapClock.ticks
    }

    /// A negative age, from a date set back, counts as fresh and never as expired.
    static func shouldKeepTrying(age: TimeInterval) -> Bool { age < giveUpAfter }

    /// One key per press, the same on every try, so the server stores and announces the SOS once.
    public static func dedupeKey(deviceId: String, pressedAt: Date) -> String {
        "sos:\(deviceId):\(Int64((pressedAt.timeIntervalSince1970 * 1000).rounded()))"
    }
}

/// Where the phone was, as the five flat keys the server validates (`services/api/src/lib/alertLocation.ts`).
/// A missing or impossible position gives no keys and never holds the alert back.
public enum SosLocation {
    public static func metadata(_ fix: CLLocation?, now: Date) -> [String: String] {
        // Core Location marks an invalid position with a negative horizontal accuracy.
        guard let fix, fix.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(fix.coordinate),
              fix.timestamp.timeIntervalSince1970 > 0 else { return [:] }
        return [
            "lat": decimal(fix.coordinate.latitude, places: 6),
            "lng": decimal(fix.coordinate.longitude, places: 6),
            "accuracyM": decimal(fix.horizontalAccuracy, places: 1),
            "takenAt": iso(fix.timestamp),
            "ageSeconds": String(Int(max(0, now.timeIntervalSince(fix.timestamp)))),
        ]
    }

    /// The newer of the two positions; either can be missing.
    public static func newest(_ a: CLLocation?, _ b: CLLocation?) -> CLLocation? {
        guard let a else { return b }
        guard let b else { return a }
        return a.timestamp >= b.timestamp ? a : b
    }

    /// Plain digits with a point in every language: the server refuses an exponent, a comma or Arabic digits.
    private static func decimal(_ value: Double, places: Int) -> String {
        String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

/// How long an SOS has waited, without the phone's date and time: those can be wrong, or be corrected while it waits.
/// Rule for every doubt (lead, 23 Dec): an SOS never looks older than we know it is, so a doubt gives no value and the
/// server then uses the time of arrival.
public struct SosClock: Codable, Equatable {
    /// Seconds since the phone started, sleep included.
    let ticks: TimeInterval
    /// When the phone started, by its date and time. Setting the clock moves it as well.
    let bootedAt: TimeInterval

    public static func now() -> SosClock? {
        let ticks = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard ticks > 0, let bootedAt = RingBootSession.current() else { return nil }
        return SosClock(ticks: TimeInterval(ticks) / 1_000_000_000, bootedAt: bootedAt)
    }

    /// Whole milliseconds since `tap`, or nil when the phone was restarted in between or that can't be told. A restart
    /// moves `bootedAt` by at least the time the restart takes. iOS has no id of a start that an app can read, so a
    /// clock that was corrected by more than the tolerance looks the same and gives no value either.
    func waitedMs(since tap: SosClock) -> Int64? {
        guard ticks >= tap.ticks, abs(bootedAt - tap.bootedAt) < 5 else { return nil }
        return Int64(((ticks - tap.ticks) * 1000).rounded())
    }
}

/// One press of the SOS button, exactly as it is sent on every try. Only `waitedMs` is new on each.
public struct SosRecord: Codable, Equatable {
    public let dedupeKey: String
    public let childId: String
    public let deviceId: String
    public let title: String
    public let pressedAt: Date
    public let metadata: [String: String]
    /// The clock at the tap. Missing in an SOS that an older version of the app saved.
    let tapClock: SosClock?
    /// Tries that ended without an answer that settles it.
    public var attempts: Int
    /// One of them failed while the phone had a connection, or while it didn't know. Missing before the first one.
    var failedOnline: Bool?

    /// `pressedAt` is the child's tap. `now` is when the record is made, which is much later after a freeze; only the
    /// age of the position is counted from it.
    public init(identity: AgentIdentity, deviceModel: String, pressedAt: Date, now: Date? = nil,
                tapClock: SosClock? = nil, fix: CLLocation?) {
        dedupeKey = SosDeliveryPolicy.dedupeKey(deviceId: identity.deviceId, pressedAt: pressedAt)
        childId = identity.childId
        deviceId = identity.deviceId
        title = "SOS from \(deviceModel)"
        self.pressedAt = pressedAt
        self.tapClock = tapClock
        // The time of the press travels too: a queued SOS can arrive hours later, also without a position.
        metadata = SosLocation.metadata(fix, now: now ?? pressedAt)
            .merging(["deviceId": identity.deviceId, "tappedAt": SosLocation.iso(pressedAt)]) { old, _ in old }
        attempts = 0
    }

    /// The signed request, or nil while the pairing cannot be read. Signed anew on every try: the server refuses a
    /// signature older than five minutes and any nonce it has seen.
    func request(clock: SosClock? = .now()) -> URLRequest? {
        var metadata = self.metadata
        if let tapClock, let waited = clock?.waitedMs(since: tapClock) { metadata["waitedMs"] = String(waited) }
        return AlertReporter(hmacSecret: AlertReporter.pairedHmacSecret()).makeRequest(
            category: "sos", severity: "critical", title: title, body: "Your child pressed the SOS button",
            childId: childId, metadata: metadata, dedupeKey: dedupeKey)
    }
}

/// Every SOS still waiting for the server, in the app group, so it survives the app closing and a restart.
public enum SosPendingStore {
    static let key = "sos.pending"
    private static let failedKey = "sos.failedAt"
    private static let failedOfflineKey = "sos.failedOffline"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    public static func load() -> [SosRecord] {
        guard let data = defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SosRecord].self, from: data)) ?? []
    }

    public static func save(_ records: [SosRecord]) {
        guard !records.isEmpty else { return remove() }
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults?.set(data, forKey: key)
    }

    /// The pairing went or a new one came. Set by the host app: what iOS was already given must go too.
    static var onCleared: (() -> Void)?

    public static func clear() {
        remove()
        failedAt = nil
        onCleared?()
    }

    /// When the child's last SOS failed, until the next press. iOS can close the app before the child looks, and then
    /// the screen must still say that nobody was told. Only the time: the position goes with the SOS.
    static var failedAt: Date? {
        get { defaults?.object(forKey: failedKey) as? Date }
        set {
            defaults?.set(newValue, forKey: failedKey)
            if newValue == nil { defaults?.removeObject(forKey: failedOfflineKey) }
        }
    }

    /// Why it failed: no internet for a day. False for everything else, also when the reason is not known.
    static var failedOffline: Bool {
        get { defaults?.bool(forKey: failedOfflineKey) ?? false }
        set { defaults?.set(newValue, forKey: failedOfflineKey) }
    }

    private static func remove() { defaults?.removeObject(forKey: key) }
}

/// The body of each SOS that iOS was given to send. It holds the position, so it must not outlive its SOS.
struct SosUploadFiles {
    let folder: URL?

    static let app = SosUploadFiles(folder: try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))

    func url(_ key: String) -> URL? { folder?.appendingPathComponent(Self.name(key)) }

    func remove(_ key: String) {
        if let file = url(key) { try? FileManager.default.removeItem(at: file) }
    }

    func removeAll(except keys: Set<String>) {
        let kept = Set(keys.map(Self.name))
        for file in all where !kept.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    /// True before the first unlock after a restart. The saved list then reads as empty, so nothing may be judged by it.
    var areLocked: Bool { all.contains { (try? Data(contentsOf: $0)) == nil } }

    private var all: [URL] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.lastPathComponent.hasPrefix("sos-") && $0.pathExtension == "json" }
    }

    private static func name(_ key: String) -> String { key.replacingOccurrences(of: ":", with: "-") + ".json" }
}
