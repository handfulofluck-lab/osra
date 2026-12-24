import Darwin
import FamilyShieldAgent
import Foundation

/// The rules of an SOS on the Mac (#2032). They are the iPhone's (#2030) and Android's (`SosDeliveryPolicy.kt`):
/// the same countdown, gaps, 24-hour limit and key. The iPhone's copy is not on `main` yet; when it is, this type
/// goes and the Mac uses that one.
public enum SosRules {
    /// Seconds between the press and the send, with Cancel on screen.
    public static let countdown: TimeInterval = 5
    /// After a day the SOS is no longer tried (#1507).
    public static let giveUpAfter: TimeInterval = 24 * 60 * 60
    /// A second press this soon after one that is waiting or has arrived is the same call for help.
    public static let samePress: TimeInterval = 60
    /// An hour-old "Alert sent" must not read as the answer to a new emergency.
    public static let sentShownFor: TimeInterval = 60 * 60

    private static let firstDelays: [TimeInterval] = [2, 4, 10, 20, 40]

    public enum Outcome: Equatable, Sendable { case delivered, retry, refused }

    /// What one answer means. Only the server's own stored alert, a 200 or 201 with `alert.id`, counts as
    /// delivered: a hotel's Wi-Fi page also answers 200. 401, 403, 408, 429 and 5xx are tried again; any other 4xx
    /// is a refusal that repeating cannot change.
    public static func outcome(status: Int?, body: Data?) -> Outcome {
        switch status {
        case 200?, 201?:
            let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let id = (object?["alert"] as? [String: Any])?["id"] as? String
            return id?.isEmpty == false ? .delivered : .retry
        case 401?, 403?, 408?, 429?: return .retry
        case .some(400..<500): return .refused
        default: return .retry
        }
    }

    /// The gap before the next try. `jitter` is in -1...1 and moves the longer gaps by up to 20 %, so computers that
    /// lost the same connection do not come back in step.
    public static func delay(afterAttempts attempts: Int, age: TimeInterval, jitter: Double) -> TimeInterval {
        let index = max(0, attempts - 1)
        let old = age >= 30 * 60
        if !old, index < 2 { return firstDelays[index] }
        let base = old ? 300 : (index < firstDelays.count ? firstDelays[index] : 60)
        return base * (1 + 0.2 * min(1, max(-1, jitter)))
    }
}

/// A point in time that a changed date cannot move: seconds since this start of the Mac, sleep included.
public struct SosMoment: Codable, Equatable, Sendable {
    public var ticks: TimeInterval
    /// macOS gives every start its own id, so a restart is never mistaken for a corrected clock.
    public var boot: String

    public init(ticks: TimeInterval, boot: String) {
        self.ticks = ticks
        self.boot = boot
    }

    public static func now() -> SosMoment? {
        let ticks = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        var size = 0
        guard ticks > 0, sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let boot = String(cString: buffer)
        return boot.isEmpty ? nil : SosMoment(ticks: TimeInterval(ticks) / 1_000_000_000, boot: boot)
    }

    /// Seconds since `earlier`, or nil when the Mac was restarted in between.
    public func since(_ earlier: SosMoment) -> TimeInterval? {
        guard boot == earlier.boot, ticks >= earlier.ticks else { return nil }
        return ticks - earlier.ticks
    }
}

/// One press of the SOS button. It holds no position: the Mac agent has no location service.
public struct SosPress: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case counting, waiting, sent, refused, expired

        /// Still on its way, so it is kept on disk.
        var isOpen: Bool { self == .counting || self == .waiting }
    }

    public let key: String
    /// The account that pressed. Another account on this Mac is never told about it.
    public let user: UInt32
    public let childId: String
    public let deviceId: String
    public let pressedAt: Date
    public let moment: SosMoment?
    public var stage: Stage
    public var attempts = 0

    public init(user: UInt32, childId: String, deviceId: String, pressedAt: Date, moment: SosMoment?, stage: Stage) {
        // One key per press, the same on every try, so the server stores and announces the SOS once.
        key = "sos:\(deviceId):\(Int64((pressedAt.timeIntervalSince1970 * 1000).rounded()))"
        self.user = user
        self.childId = childId
        self.deviceId = deviceId
        self.pressedAt = pressedAt
        self.moment = moment
        self.stage = stage
    }

    /// How old the press is. The date decides only after a restart; one that was set back counts as fresh, because
    /// losing an SOS is worse than sending it late.
    func age(now: Date, moment current: SosMoment?) -> TimeInterval {
        if let moment, let elapsed = current?.since(moment) { return elapsed }
        return max(0, now.timeIntervalSince(pressedAt))
    }

    /// The alert, in the shape the phones send. `waitedMs` lets the server show when a late SOS was pressed. It is
    /// left out after a restart: an SOS never looks older than we know it is.
    func payload(moment current: SosMoment?) -> [String: Any] {
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var metadata = ["deviceId": deviceId, "tappedAt": time.string(from: pressedAt)]
        if let moment, let waited = current?.since(moment) {
            metadata["waitedMs"] = String(Int64((waited * 1000).rounded()))
        }
        return ["childId": childId, "deviceId": deviceId, "category": "sos", "severity": "critical",
                "title": "SOS from Mac", "body": "Your child pressed the SOS button",
                "metadata": metadata, "dedupeKey": key]
    }
}

/// Every SOS that is still on its way, so it survives a restart of the daemon or of the Mac. Root's file, `0600`:
/// a standard account can neither read it nor remove an SOS from it. It goes when nothing is waiting.
public struct SosStore {
    public static let defaultURL = URL(fileURLWithPath: "/Library/Application Support/OSRA/sos-pending.json")

    public let url: URL

    public init(url: URL = SosStore.defaultURL) { self.url = url }

    public func load() -> [SosPress] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return ((try? JSONDecoder().decode([SosPress].self, from: data)) ?? []).filter { $0.stage.isOpen }
    }

    public func save(_ presses: [SosPress]) throws {
        let open = presses.filter { $0.stage.isOpen }
        let files = FileManager.default
        guard !open.isEmpty else {
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            return
        }
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        // Written beside the real file and renamed, so a crash never leaves half an SOS.
        let temporary = directory.appendingPathComponent(url.lastPathComponent + ".tmp")
        try? files.removeItem(at: temporary)
        guard files.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(open),
                               attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// One try: the signed `POST /v1/alerts/internal`, signed anew each time because the server refuses a signature
/// older than five minutes and any nonce it has seen.
enum SosSender {
    static func request(_ press: SosPress, identity: AgentIdentity, moment: SosMoment?) -> URLRequest? {
        guard let secret = identity.hmacSecret, !secret.isEmpty,
              let body = try? JSONSerialization.data(withJSONObject: press.payload(moment: moment), options: [.sortedKeys])
        else { return nil }
        var request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/alerts/internal"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The child reads "Sending SOS…" until this ends: 10 seconds at most, as on Android (#2066).
        request.timeoutInterval = 10
        request.httpBody = body
        for (header, value) in InternalSigner.sign(secret: secret, body: body) {
            request.setValue(value, forHTTPHeaderField: header)
        }
        return request
    }

    static func send(_ press: SosPress, identity: AgentIdentity) async -> SosRules.Outcome {
        guard let request = request(press, identity: identity, moment: .now()),
              let (data, response) = try? await URLSession.shared.data(for: request) else { return .retry }
        return SosRules.outcome(status: (response as? HTTPURLResponse)?.statusCode, body: data)
    }
}
