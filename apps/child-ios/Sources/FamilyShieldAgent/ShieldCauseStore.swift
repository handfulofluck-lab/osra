import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// U105, Codex's first finding: the shield's **text** and its **tap** must come from the same cause, and that cause
/// belongs to **one shield**, not to the device.
///
/// The action delegate is handed an opaque `ApplicationToken`, `WebDomainToken` or `ActivityCategoryToken` and never
/// learns the bundle identifier, so it cannot resolve the cause itself. The configuration side can. This records what
/// was resolved when a shield was drawn, keyed by the same opaque target the tap will carry.
///
/// The first version kept a single device-wide "last drawn" slot. The system asks for configurations for several
/// shielded apps, so the second one erased the first: a shield reading "Blocked by Bedtime" for app A could send a
/// time request because app B's daily-limit configuration was drawn after it. Keying by target removes the second
/// shield from the question entirely.
public enum ShieldCauseStore {
    /// The app-group `UserDefaults` key the first version used. Only removed now, never read (#1787).
    private static let legacyMapKey = "u105.shieldCauseByTarget"
    /// Enough for a family's blocked apps and sites; the map is pruned oldest-first past this, so a device that has
    /// blocked hundreds of apps over months cannot grow the app group without bound.
    static let capacity = 64

    /// #1787: tests point the store at a temporary folder; the extensions always use the app-group container.
    static var directoryOverride: URL?

    /// #1787: where the map lives. The configuration extension writes it and the **separate** action-extension
    /// process reads it, so it is a file in the shared container, replaced atomically under a lock — the same pattern
    /// as the daily-limit state (`DailyScreenTimeFileStore`). The first version used app-group `UserDefaults` with an
    /// unlocked read-modify-write: two configurations drawn at once could drop each other's entry, and another
    /// process may read a cached copy (#732 saw the same staleness for preferences). On the test iPhone a daily-limit
    /// shield's tap then found no entry and sent an ordinary access request.
    static var directory: URL? {
        directoryOverride ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AgentIdentityStore.suiteName)
    }

    private static var fileURL: URL? { directory?.appendingPathComponent("shield-causes.json") }
    private static var lockURL: URL? { directory?.appendingPathComponent("shield-causes.lock") }

    /// What a shield was drawn for.
    public struct Cause: Equatable {
        public let isDailyLimit: Bool
        public let resetsAt: Date?

        public init(isDailyLimit: Bool, resetsAt: Date?) {
            self.isDailyLimit = isDailyLimit
            self.resetsAt = resetsAt
        }
    }

    /// One stored row: `s` orders rows for pruning, `d` is the daily-limit flag, `r` the reset instant or nil.
    struct Row: Codable, Equatable {
        let s: Int
        let d: Bool
        let r: Double?
    }

    /// Records the situation the configuration side resolved, against every target that shield can be tapped on.
    ///
    /// An app shielded through a group's category is configured with both an application and a category, and iOS may
    /// raise the tap as either token, so the cause is filed under each key it can arrive as.
    ///
    /// Returns false when the row could not be written (no container, lock or write failure), so the caller can log it.
    @discardableResult
    public static func record(_ situation: ShieldText.Situation, for targets: [String]) -> Bool {
        recordFailure(situation, for: targets) == nil
    }

    /// Like `record`, but says **why** a write failed (#1787: on the test iPhone the configuration extension's
    /// write failed, and the log could not say at which step). nil means the row landed.
    public static func recordFailure(_ situation: ShieldText.Situation, for targets: [String]) -> Failure? {
        let keys = targets.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return nil }
        let cause: Cause
        switch situation {
        case .dailyLimit(let resetsAt), .dailyLimitRequestSent(let resetsAt):
            cause = Cause(isDailyLimit: true, resetsAt: resetsAt)
        case .window:
            cause = Cause(isDailyLimit: false, resetsAt: nil)
        }
        do {
            try withLock {
                var map = stored()
                let next = (map.values.map(\.s).max() ?? 0) + 1
                for key in keys {
                    map[key] = Row(s: next, d: cause.isDailyLimit, r: cause.resetsAt?.timeIntervalSince1970)
                }
                while map.count > capacity, let oldest = map.min(by: { $0.value.s < $1.value.s })?.key {
                    map.removeValue(forKey: oldest)
                }
                try write(map)
            }
            return nil
        } catch let failure as Failure {
            return failure
        } catch {
            return .write
        }
    }

    /// The cause recorded for one shield target, nil when that shield has not been drawn since this was installed.
    ///
    /// Never takes the lock: the file is replaced atomically, so a reader sees the previous or the new map whole.
    public static func cause(for target: String) -> Cause? {
        guard let row = stored()[target] else { return nil }
        return Cause(isDailyLimit: row.d, resetsAt: row.r.map { Date(timeIntervalSince1970: $0) })
    }

    /// The reset instant when the shield on `target` is the daily limit — the tap then asks for time.
    ///
    /// nil means "not the daily limit", so the tap sends an ordinary access request. A missing entry reads as nil on
    /// purpose: a tap that cannot be tied to a drawn configuration must not invent a time request.
    public static func timeRequestResetsAt(for target: String) -> Date? {
        guard let cause = cause(for: target), cause.isDailyLimit else { return nil }
        return cause.resetsAt
    }

    /// Forget every recorded cause. Used by tests and when the device is unpaired.
    public static func clear() {
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.removeObject(forKey: legacyMapKey)
        try? withLock {
            guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else { return }
            try FileManager.default.removeItem(at: url)
        }
    }

    private static func stored() -> [String: Row] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Row].self, from: data)) ?? [:]
    }

    private static func write(_ map: [String: Row]) throws {
        guard let url = fileURL else { throw Failure.noContainer }
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        do {
            try JSONEncoder().encode(map).write(to: url, options: options)
        } catch {
            throw Failure.write
        }
    }

    /// #1787 device row: why a write failed, as one fixed word for the log (no path, no errno text).
    public enum Failure: String, Error {
        case noContainer = "no_container"
        case directory = "directory"
        case lockOpen = "lock_open"
        case lockAcquire = "lock_acquire"
        case write = "write"
    }

    /// Runs `body` holding an exclusive `flock` on the lock file. `flock` locks belong to the open file description,
    /// so this orders writers across the extension processes **and** across threads of one process.
    private static func withLock(_ body: () throws -> Void) throws {
        guard let directory, let lockURL else { throw Failure.noContainer }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw Failure.directory
        }
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw Failure.lockOpen }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw Failure.lockAcquire }
        defer { flock(descriptor, LOCK_UN) }
        try body()
    }
}

/// #1787: what a shield tap asks for, decided on the tap side.
///
/// On the test iPhone (12 Dec, Kids 60) the configuration extension's write failed (`recorded=false`) and the
/// daily shield's tap arrived on the **category** handler (`app_keys=0`), so the drawn cause never reached the tap.
/// A recorded row still wins when there is one. Without one, the tap derives the daily limit only when it is
/// the only thing that can be holding the screen:
/// - the tap came through a **category** (the daily store shields `.all(except:)` categories);
/// - the daily limit is spent right now (the same snapshot the screen read);
/// - no routine or bedtime is running for any app;
/// - no other OSRA store (parent rules, app groups, Lock, Pause internet) shields that category.
/// Anything else stays an access request: a tap that cannot be tied to the daily limit never invents a time request.
public enum ShieldTapCause {
    public enum Source: String { case recorded, derived, none }

    public static func timeRequestResetsAt(target: String, handler: String, dailyLimitResetsAt: Date?,
                                           anyWindowActive: Bool,
                                           otherStoreShieldsTarget: () -> Bool) -> (resetsAt: Date?, source: Source) {
        if let cause = ShieldCauseStore.cause(for: target) {
            return (cause.isDailyLimit ? cause.resetsAt : nil, .recorded)
        }
        guard handler == "category", let resetsAt = dailyLimitResetsAt, !anyWindowActive,
              !otherStoreShieldsTarget() else {
            return (nil, .none)
        }
        return (resetsAt, .derived)
    }
}

/// The key a shield's opaque target is stored under. Both sides build it from the same token with the same encoder,
/// so the configuration that drew the shield and the tap on that shield meet at one string.
public enum ShieldTargetKey {
    public static func make<T: Encodable>(_ kind: String, _ token: T) -> String {
        let encoded = (try? JSONEncoder().encode(token))?.base64EncodedString() ?? "unknown"
        return "\(kind):\(encoded)"
    }
}
