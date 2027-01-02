import Foundation
import OSLog

#if os(iOS)
import AlarmKit
import AppIntents
import SwiftUI
#endif

enum RingAlarmLog {
    private static let logger = Logger(subsystem: "com.osratech.child", category: "Ring")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func error(_ operation: String, _ error: Error) {
        let nsError = error as NSError
        logger.error("\(operation, privacy: .public) failed type=\(String(describing: type(of: error)), privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)")
    }
}

/// What a ring needs from iOS. Apart from AlarmKit, so that a list iOS doesn't give, or an alarm that is still being
/// set, can be tried in a test.
struct RingAlarmSystem {
    /// This app's own alarms.
    var ids: () throws -> Set<UUID>
    var cancel: (UUID) throws -> Void
    /// Asks iOS for an alarm at this time. It is there when this returns.
    var schedule: @MainActor (UUID, Date) async throws -> Void = { _, _ in }

    static let live = RingAlarmSystem(
        ids: {
            #if os(iOS)
            if #available(iOS 26.0, *) { return Set(try AlarmManager.shared.alarms.map(\.id)) }
            #endif
            return []
        },
        cancel: { id in
            #if os(iOS)
            if #available(iOS 26.0, *) { try AlarmManager.shared.cancel(id: id) }
            #endif
        },
        schedule: { id, fireDate in
            #if os(iOS)
            guard #available(iOS 26.0, *) else { throw RingCommandError.unsupportedOS }
            let alert = AlarmPresentation.Alert(
                title: LocalizedStringResource("ring_alarm_title", table: "Localizable", bundle: .module),
                stopButton: AlarmButton(text: LocalizedStringResource("ring_dismiss", table: "Localizable", bundle: .module),
                                        textColor: .white, systemImageName: "arrow.up.forward.app"))
            let attributes = AlarmAttributes<RingAlarmMetadata>(
                presentation: AlarmPresentation(alert: alert), metadata: RingAlarmMetadata(),
                tintColor: Color(red: 11 / 255, green: 93 / 255, blue: 87 / 255))
            let configuration: AlarmManager.AlarmConfiguration<RingAlarmMetadata> = .alarm(
                schedule: .fixed(fireDate), attributes: attributes,
                stopIntent: StopRingButtonIntent(), sound: .default)
            _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
            #else
            throw RingCommandError.unsupportedOS
            #endif
        })
}

#if os(iOS)
@available(iOS 26.0, *)
private struct RingAlarmMetadata: AlarmMetadata {}

@available(iOS 26.0, *)
struct StopRingButtonIntent: LiveActivityIntent {
    static var title: LocalizedStringResource {
        LocalizedStringResource("ring_dismiss", table: "Localizable", bundle: .module)
    }
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some IntentResult {
        _ = await RingController.shared.resume()
        return .result()
    }
}
#endif

@MainActor
public final class AlarmKitRingBackend: RingBackend {
    private let leadTime: TimeInterval
    private let chainInterval: TimeInterval
    private let now: () -> Date
    private let defaults: UserDefaults?
    private let system: RingAlarmSystem
    var activeAlarmIDs: Set<UUID> = []
    /// Rings that iOS is being asked for right now: its list doesn't show them yet. One entry for each call.
    private var beingSet: [UUID] = []

    public convenience init(leadTime: TimeInterval = 5, chainInterval: TimeInterval = 6,
                            now: @escaping () -> Date = Date.init,
                            defaults: UserDefaults? = UserDefaults(suiteName: AgentIdentityStore.suiteName)) {
        self.init(leadTime: leadTime, chainInterval: chainInterval, now: now, defaults: defaults, system: .live)
    }

    init(leadTime: TimeInterval = 5, chainInterval: TimeInterval = 6, now: @escaping () -> Date = Date.init,
         defaults: UserDefaults?, system: RingAlarmSystem) {
        self.system = system
        self.leadTime = leadTime
        self.chainInterval = chainInterval
        self.now = now
        self.defaults = defaults
        self.activeAlarmIDs = Self.loadActiveAlarmIDs(from: defaults)
        Self.clearLegacyActiveCommandIDs(from: defaults)
    }

    public var available: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    public func requestAuthorization() async -> Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                RingAlarmLog.info("authorization state=\(String(describing: state))")
                return state == .authorized
            } catch {
                RingAlarmLog.error("authorization", error)
                return false
            }
        }
        #endif
        return false
    }

    public func schedule(_ id: UUID, until: Date? = nil) async throws {
        do {
            // Clearing any leftover chain before scheduling is best-effort: on a first ring,
            // or after part of a previous chain has already fired, the ids do not exist yet.
            try? cancelAll(for: id)
            activeAlarmIDs.subtract(sentinelIDs(for: id, until: nil))
            activeAlarmIDs.insert(id)
            persistActiveAlarmIDs()
            let base = now()
            let maxOffset = min(RingPolicy.duration, until?.timeIntervalSince(base) ?? RingPolicy.duration)
            guard maxOffset > 0 else { return }
            let offset = min(leadTime, maxOffset)
            let fireDate = base.addingTimeInterval(offset)
            RingAlarmLog.info("schedule fireDate=\(fireDate.timeIntervalSince1970) offset=\(offset) id=\(id.uuidString)")
            beingSet.append(id)
            defer { if let call = beingSet.firstIndex(of: id) { beingSet.remove(at: call) } }
            try await system.schedule(id, fireDate)
        } catch {
            RingAlarmLog.error("schedule", error)
            forget(id, existing: try? system.ids())
            throw error
        }
    }

    /// iOS refuses a new alarm when too many are waiting, and an alarm survives an app that was closed or replaced.
    /// `alarms` holds this app's own alarms only.
    @discardableResult
    public func clearAlarms(except id: UUID?) -> Bool {
        let existing: Set<UUID>
        do {
            existing = try system.ids()
        } catch {
            RingAlarmLog.error("list old alarms", error)
            return false
        }
        // A number without an alarm goes, but not that of a ring iOS is still being asked for (#1806).
        activeAlarmIDs.formIntersection(existing.union(beingSet))
        let stray = strayIDs(in: existing, for: id)
        var left = 0
        for alarm in stray {
            do {
                try system.cancel(alarm)
                activeAlarmIDs.remove(alarm)
            } catch {
                RingAlarmLog.error("cancel old alarm", error)
                left += 1
            }
        }
        persistActiveAlarmIDs()
        RingAlarmLog.info("old alarms found=\(stray.count) left=\(left)")
        return left == 0
    }

    /// Fails when iOS doesn't give the list: an alarm nobody could look for isn't a cancelled one, and its number stays.
    public func stop(_ id: UUID) async throws {
        try cancelAll(for: id)
        activeAlarmIDs.subtract(alarmIDs(for: id, until: nil))
        persistActiveAlarmIDs()
    }

    public func isAlerting(_ id: UUID) async -> Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            do {
                let alarms = try AlarmManager.shared.alarms
                return alarms.first(where: { $0.id == id })?.state == .alerting
            } catch {
                return false
            }
        }
        #endif
        return false
    }

    /// The alarm chain is a dismissal fallback, not a second voice. Once the main alarm is
    /// alerting, remove the sentinels so one ring command cannot present several system alarms.
    public func cancelSentinels(for id: UUID) async {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let sentinels = sentinelIDs(for: id, until: nil)
            let existing = (try? Set(AlarmManager.shared.alarms.map(\.id))) ?? []
            for sentinel in sentinels where existing.contains(sentinel) {
                try? AlarmManager.shared.cancel(id: sentinel)
            }
            activeAlarmIDs.subtract(sentinels)
            persistActiveAlarmIDs()
        }
        #endif
    }

    public func scheduledIDs() async throws -> Set<UUID> {
        do {
            return activeAlarmIDs.intersection(try system.ids())
        } catch {
            RingAlarmLog.error("scheduledIDs", error)
            throw error
        }
    }

    public func updates() async -> AsyncStream<Set<UUID>> {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let manager = AlarmManager.shared
            return AsyncStream { continuation in
                let task = Task {
                    for await alarms in manager.alarmUpdates {
                        let all = Set(alarms.map(\.id))
                        continuation.yield(activeAlarmIDs.intersection(all))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        #endif
        return AsyncStream { $0.finish() }
    }
}

extension AlarmKitRingBackend {
    static let activeAlarmIDsKey = "ring.alarmKit.activeAlarmIDs"
    static let legacyActiveCommandIDsKey = "ring.alarmKit.activeCommandIDs"

    private func persistActiveAlarmIDs() {
        let strings = activeAlarmIDs.map { $0.uuidString }
        defaults?.set(strings, forKey: Self.activeAlarmIDsKey)
    }

    private static func loadActiveAlarmIDs(from defaults: UserDefaults?) -> Set<UUID> {
        guard let strings = defaults?.stringArray(forKey: activeAlarmIDsKey) else { return [] }
        return Set(strings.compactMap { UUID(uuidString: $0) })
    }

    private static func clearLegacyActiveCommandIDs(from defaults: UserDefaults?) {
        defaults?.removeObject(forKey: legacyActiveCommandIDsKey)
    }

    func chainDates(until: Date? = nil) -> [TimeInterval] {
        let base = now()
        let maxOffset = min(RingPolicy.duration, until?.timeIntervalSince(base) ?? RingPolicy.duration)
        guard maxOffset > 0 else { return [] }
        let firstOffset = min(leadTime, maxOffset)
        var dates: [TimeInterval] = [firstOffset]
        var offset = firstOffset + chainInterval
        while offset <= maxOffset + .ulpOfOne {
            dates.append(offset)
            offset += chainInterval
        }
        return dates
    }

    func sentinelCount(until: Date? = nil) -> Int {
        let base = now()
        let maxOffset = min(RingPolicy.duration, until?.timeIntervalSince(base) ?? RingPolicy.duration)
        guard leadTime < maxOffset else { return 0 }
        return Int((maxOffset - leadTime) / chainInterval)
    }

    func sentinelIDs(for commandID: UUID, until: Date? = nil) -> [UUID] {
        let count = sentinelCount(until: until)
        guard count > 0 else { return [] }
        return (1...count).map { sentinelID(for: commandID, index: $0) }
    }

    func sentinelID(for commandID: UUID, index: Int) -> UUID {
        var hex = commandID.uuidString
        let suffix = String(format: "%012x", index)
        let prefixEnd = hex.index(hex.startIndex, offsetBy: 24)
        hex = String(hex[..<prefixEnd]) + suffix
        return UUID(uuidString: hex)!
    }

    func alarmIDs(for commandID: UUID, until: Date? = nil) -> Set<UUID> {
        Set([commandID] + sentinelIDs(for: commandID, until: until))
    }

    /// Alarms of rings that are over. One phone has one ring, so everything that isn't this ring's is left over.
    func strayIDs(in existing: Set<UUID>, for commandID: UUID?) -> Set<UUID> {
        guard let commandID else { return existing }
        return existing.subtracting(alarmIDs(for: commandID))
    }

    /// An alarm that iOS refused leaves no number behind. When the list can't be read, the number stays: a later Stop
    /// must still find an alarm that is there after all. So it does while iOS is being asked for the same ring again.
    func forget(_ id: UUID, existing: Set<UUID>?) {
        guard let existing, !existing.contains(id), !beingSet.contains(id) else { return }
        activeAlarmIDs.remove(id)
        persistActiveAlarmIDs()
    }
}

extension AlarmKitRingBackend {
    private func cancelAll(for id: UUID) throws {
        let existing = try system.ids()
        var firstError: Error?
        for alarmID in alarmIDs(for: id, until: nil) where existing.contains(alarmID) {
            do {
                try system.cancel(alarmID)
            } catch {
                RingAlarmLog.error("cancel \(alarmID.uuidString)", error)
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }
}

/// #880: the real AlarmKit permission, for the row on the status screen.
public extension AlarmRingingAuthorizer {
    /// The backend is built **inside** the body: `AlarmKitRingBackend.init` is `@MainActor`, and a default
    /// argument is evaluated in a nonisolated context (`AlarmKitRingBackend.swift:291` in CI, 24 Nov).
    @MainActor
    static func alarmKit(backend: RingBackend? = nil) -> AlarmRingingAuthorizer {
        let backend = backend ?? AlarmKitRingBackend()
        return AlarmRingingAuthorizer(
            available: backend.available,
            read: {
                #if os(iOS)
                if #available(iOS 26.0, *) {
                    switch AlarmManager.shared.authorizationState {
                    case .authorized: return .approved
                    case .denied: return .denied
                    default: return .notDetermined
                    }
                }
                #endif
                return .notDetermined
            },
            ask: { await backend.requestAuthorization() }
        )
    }
}
