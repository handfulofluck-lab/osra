import Foundation
import os

/// The device command queue, as the Android agent drains it (5.5 PR D, #372): `GET /v1/devices/:id/commands?ack=1`
/// with the device token, then `POST /v1/devices/:id/commands/:commandId/ack` for each. A push only wakes the
/// app (`{"w":"1"}`, no command in it, #319); the command itself comes over this authenticated channel.
public struct DeviceCommand: Decodable, Equatable {
    public var id: String
    public var type: String
    public var payload: [String: String]?
    /// The grant in a well-formed `bonus_time` command. A malformed grant leaves the command poll usable.
    let bonusGrant: DailyScreenTimeGrant?
    /// The server's times for this command; nil when missing or unreadable. `reset_pin` refuses without them.
    let issuedAt: Date?
    let expiresAt: Date?

    public init(id: String, type: String, payload: [String: String]? = nil, issuedAt: Date? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.type = type
        self.payload = payload
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.bonusGrant = nil
    }

    private enum CodingKeys: String, CodingKey { case id, type, payload, ts, expiresAt }

    private struct BonusPayload: Decodable {
        let minutes: Int
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        issuedAt = (try? container.decode(String.self, forKey: .ts)).flatMap(Self.serverDate)
        expiresAt = (try? container.decode(String.self, forKey: .expiresAt)).flatMap(Self.serverDate)
        if container.contains(.payload) {
            // A malformed payload is not an absent ring target.
            payload = (try? container.decode([String: String].self, forKey: .payload)) ?? ["ringId": "\u{0}"]
        } else {
            payload = nil
        }
        guard type == "bonus_time",
              let bonus = try? container.decode(BonusPayload.self, forKey: .payload), bonus.minutes > 0,
              let issuedAt else {
            bonusGrant = nil
            return
        }
        bonusGrant = DailyScreenTimeGrant(id: id, minutes: bonus.minutes, issuedAt: issuedAt)
    }

    private static func serverDate(_ timestamp: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: timestamp) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: timestamp)
    }
}

/// What the iOS agent does with a command. iOS enforces through Screen Time, so it handles what changes the
/// rules and refuses the rest out loud: a parent must see "failed", never a silent "delivered".
public enum CommandAction: Equatable {
    /// Fetch the rules again; a withdrawn consent then answers 428 and clears everything.
    case syncRules
    /// Extends the current local day's cumulative Screen Time limit.
    case bonusTime
    /// Consent was revoked: stop an active ring locally and sync the now-empty rules.
    case consentRevoked
    /// A fresh point for the parent's map, uploaded before the ack (5.5 PR E).
    case locateNow
    /// #1108: a new parent PIN from the Parent app.
    case resetPin
    case ring
    case stopRing
    /// #1089: shield (or clear) a Screen Time store — a device lock, or the apps-and-websites pause.
    case shield(ShieldSet)
    case unshield(ShieldSet)
    /// Not something this agent can do; acked `failed` with the reason.
    case unsupported

    public static func forType(_ type: String) -> CommandAction {
        switch type {
        case "rules_updated", "consent_granted": return .syncRules
        case "consent_revoked": return .consentRevoked
        case "bonus_time": return .bonusTime
        case "locate_now": return .locateNow
        case "reset_pin": return .resetPin
        case "ring": return .ring
        case "stop_ring": return .stopRing
        // #1089: `pause` is the device pause and shares the lock store, so one Unlock clears either. The
        // internet pair has its own store; resuming the internet never lifts a lock.
        case "lock", "pause": return .shield(.lock)
        case "unlock", "resume": return .unshield(.lock)
        case "pause_internet": return .shield(.internet)
        case "resume_internet": return .unshield(.internet)
        default: return .unsupported
        }
    }
}

/// One answer to the poll: the commands, and whether the server still holds this device's push token.
public struct CommandPoll: Equatable {
    public var commands: [DeviceCommand]
    /// `X-Push-Token` (#383): false only on an explicit `none`. An older server sends no header, and then
    /// nothing changes.
    public var serverHasPushToken: Bool
    /// The server's time in this same answer; nil when its `Date` header is missing or unreadable.
    var serverClock: ServerClock?

    public init(commands: [DeviceCommand], serverHasPushToken: Bool = true) {
        self.commands = commands
        self.serverHasPushToken = serverHasPushToken
    }
}

/// #1108: the server's time, carried on by the phone's running clock, which counts sleep and which nobody can set. A
/// child who changes the phone's date can neither stop a PIN reset nor bring an expired one back.
struct ServerClock: Equatable {
    let date: Date
    let ticks: TimeInterval

    init(date: Date, ticks: TimeInterval = Self.runningClock()) {
        self.date = date
        self.ticks = ticks
    }

    /// An HTTP `Date` header, always in GMT: `Sat, 26 Dec 2026 15:00:00 GMT`.
    init?(header: String?, ticks: TimeInterval = Self.runningClock()) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let header, let date = formatter.date(from: header) else { return nil }
        self.init(date: date, ticks: ticks)
    }

    func now(ticks: TimeInterval = Self.runningClock()) -> Date {
        date.addingTimeInterval(max(0, ticks - self.ticks))
    }

    static func runningClock() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}

public struct CommandClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public enum CommandError: Error, Equatable {
        case httpError(status: Int)
        case unusableResponse
        /// #690: `401 device_revoked`. This route alone never confirms a removal (`DeviceRevocation`).
        case deviceRevoked
    }

    /// Claims the pending commands by default (`ack=1`: they come back until acked, as Android's
    /// ack-capable poll). Pass `claim: false` for a true peek: rows are read but left `pending`
    /// (#760 device row: the notification service extension peeks before it tries AlarmKit).
    /// `timeout` is per request: the app drains keep the 30-second default, and the ring service
    /// extension's reduced drain passes its short NSE budget (#760).
    public func poll(_ identity: AgentIdentity, claim: Bool = true, timeout: TimeInterval = 30) async throws -> CommandPoll {
        var components = URLComponents(url: devicesURL(identity).appendingPathComponent("commands"),
                                       resolvingAgainstBaseURL: false)
        var queryItems = [URLQueryItem(name: "ack", value: "1")]
        if !claim { queryItems.append(URLQueryItem(name: "peek", value: "1")) }
        components?.queryItems = queryItems
        guard let url = components?.url else { throw CommandError.unusableResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        // A stored answer would carry an old `Date`.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        let serverClock = ServerClock(header: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        DeviceRevocation.handle(status: status, body: data)
        if DeviceRevocation.isRevoked(status: status, body: data) { throw CommandError.deviceRevoked }
        guard status == 200 else { throw CommandError.httpError(status: status) }
        guard let commands = try? JSONDecoder().decode([DeviceCommand].self, from: data) else {
            throw CommandError.unusableResponse
        }
        let pushToken = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Push-Token")
        var poll = CommandPoll(commands: commands, serverHasPushToken: pushToken != "none")
        poll.serverClock = serverClock
        return poll
    }

    /// Claims one specific pending command so it can be acked. Returns `.httpError(status: 404)`
    /// when the row is no longer pending or does not belong to this device.
    public func claim(_ identity: AgentIdentity, commandId: String) async throws {
        var request = URLRequest(url: devicesURL(identity).appendingPathComponent("commands")
            .appendingPathComponent(commandId).appendingPathComponent("claim"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CommandError.httpError(status: status) }
    }

    /// Reports a command's outcome; `detail` says why when it failed.
    public func ack(_ identity: AgentIdentity, commandId: String, ok: Bool, detail: [String: String] = [:]) async throws {
        var request = URLRequest(url: devicesURL(identity).appendingPathComponent("commands")
            .appendingPathComponent(commandId).appendingPathComponent("ack"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["status": ok ? "ok" : "failed"]
        if !detail.isEmpty { body["detail"] = detail }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CommandError.httpError(status: status) }
    }

    /// Sends a prepared request and returns the answer, or nil without one.
    func answer(to request: URLRequest) async -> (status: Int, body: Data)? {
        guard let (data, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (status, data)
    }

    private func devicesURL(_ identity: AgentIdentity) -> URL {
        identity.apiBaseURL.appendingPathComponent("v1/devices").appendingPathComponent(identity.deviceId)
    }
}

/// One drain of the command queue: on a wake push, and when the app opens.
/// Answers a `locate_now`; nil means no ack. The live one is [LocationController]; tests use a fake.
public protocol LocateNowHandling {
    func locateNow() async -> LocateAck?
}

public struct LiveLocateNow: LocateNowHandling {
    public init() {}
    public func locateNow() async -> LocateAck? { await LocationController.shared.locateNow() }
}

public protocol RingCommandHandling {
    func startRing(id: String) async -> RingCommandError?
    func stopRing(targetId: String?) async -> RingCommandError?
    func stopForConsentWithdrawal() async
}

public struct LiveRingCommands: RingCommandHandling {
    private let controller: RingController?

    public init(controller: RingController? = nil) {
        self.controller = controller
    }

    public func startRing(id: String) async -> RingCommandError? {
        await (controller ?? RingController.shared).start(commandId: id)
    }

    public func stopRing(targetId: String?) async -> RingCommandError? {
        guard let text = targetId?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return await (controller ?? RingController.shared).stop(.parentCommand)
        }
        guard let target = UUID(uuidString: text) else { return .invalidCommand }
        return await (controller ?? RingController.shared).stop(.parentCommand, commandId: target)
    }

    public func stopForConsentWithdrawal() async {
        await (controller ?? RingController.shared).stopForConsentWithdrawal()
    }
}

/// How many drains run right now.
private final class RunningDrains: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// Asks and counts in one step, so of two callers at the same moment only one gets true.
    func beginIfNone() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard count == 0 else { return false }
        count = 1
        return true
    }

    func change(by step: Int) {
        lock.lock()
        defer { lock.unlock() }
        count += step
    }
}

public enum CommandDrainer {
    private static let logger = Logger(subsystem: "com.osratech.child", category: "Commands")
    private static let running = RunningDrains()

    public struct Result: Equatable {
        public var handled: [String] = []
        public var refused: [String] = []
        /// The poll answered 428: consent was withdrawn, and the rules were synced (and so cleared).
        public var consentWithdrawn = false
        /// #690: the poll answered `device_revoked` and the rules route confirmed it; the phone was unpaired and
        /// nothing else ran.
        public var deviceRevoked = false
        /// The poll said the server holds no push token, and the stored one was sent again (#383).
        public var pushTokenResent = false
    }

    @discardableResult
    public static func drainNow(client: CommandClient = CommandClient(),
                                tokenSession: URLSession = .shared,
                                locator: LocateNowHandling = LiveLocateNow(),
                                ring: RingCommandHandling = LiveRingCommands(),
                                shield: DeviceShielding = LiveDeviceShield(),
                                sync: () async -> RuleSyncer.Outcome = { await RuleSyncer.syncNow() }) async -> Result {
        running.change(by: 1)
        defer { running.change(by: -1) }
        var result = Result()
        guard let identity = AgentIdentityStore.load() else { return result }
        // #2248: a Lock whose time has come is back before anything else, also without internet.
        PinReturn.check()
        // #2024: before the poll, so the server ends a Lock that is older than the parent PIN.
        let unlockUnknown = await PinReports.flush(identity, client: client)
        let commands: [DeviceCommand]
        let serverClock: ServerClock?
        do {
            let poll = try await client.poll(identity)
            commands = poll.commands
            serverClock = poll.serverClock
            if !poll.serverHasPushToken {
                // #383: without a token on file the server cannot wake this phone; heal it on this drain.
                let resent = await PushTokenRegistrar.resendAfterServerCleared(session: tokenSession)
                result.pushTokenResent = resent == .uploaded
            }
        } catch CommandClient.CommandError.deviceRevoked {
            // Only a rule sync can confirm the removal, and only once the first answer is old enough.
            if DeviceRevocation.secondsUntilDue() == 0 { _ = await sync() }
            result.deviceRevoked = AgentIdentityStore.load() == nil
            return result
        } catch CommandClient.CommandError.httpError(status: 428) {
            // ADR-0008 §2b: monitoring is paused. The rules endpoint answers 428 too, which clears them.
            result.consentWithdrawn = true
            await ring.stopForConsentWithdrawal()
            _ = await sync()
            return result
        } catch {
            logger.error("command poll failed: \(String(describing: error), privacy: .public)")
            return result
        }
        var firstSync: RuleSyncer.Outcome?
        var located = false
        var locateAck: LocateAck?
        for command in commands {
            switch CommandAction.forType(command.type) {
            case .syncRules:
                // Several rules_updated in one drain cost one fetch.
                let outcome: RuleSyncer.Outcome
                if let earlier = firstSync {
                    outcome = earlier
                } else {
                    outcome = await sync()
                    firstSync = outcome
                }
                let ok: Bool
                switch outcome {
                case .synced, .consentWithdrawn: ok = true
                case .notPaired, .failed: ok = false
                }
                try? await client.ack(identity, commandId: command.id, ok: ok,
                                      detail: ok ? [:] : ["reason": "rule_sync_failed"])
                if outcome == .consentWithdrawn { await ring.stopForConsentWithdrawal() }
                result.handled.append(command.type)
            case .consentRevoked:
                await ring.stopForConsentWithdrawal()
                let outcome = await sync()
                let ok: Bool
                switch outcome {
                case .synced, .consentWithdrawn: ok = true
                case .notPaired, .failed: ok = false
                }
                try? await client.ack(identity, commandId: command.id, ok: ok,
                                      detail: ok ? [:] : ["reason": "rule_sync_failed"])
                result.consentWithdrawn = true
                result.handled.append(command.type)
            case .bonusTime:
                let outcome: DailyScreenTimeGrantOutcome
                if let grant = command.bonusGrant {
                    #if os(iOS)
                    if #available(iOS 17.4, *) {
                        if firstSync == nil { firstSync = await sync() }
                        switch firstSync {
                        case .synced(let rules): outcome = DailyScreenTimeMonitor.grant(grant, for: identity, rules: rules)
                        case .consentWithdrawn: outcome = .refused("consent_withdrawn")
                        case .notPaired: outcome = .refused("not_paired")
                        case .failed, nil: outcome = .retry
                        }
                    } else {
                        outcome = .refused("not_supported")
                    }
                    #else
                    outcome = .refused("not_supported")
                    #endif
                } else {
                    outcome = .refused("invalid_payload")
                }
                switch outcome {
                case .refused(let reason):
                    try? await client.ack(identity, commandId: command.id, ok: false, detail: ["reason": reason])
                    result.refused.append(command.type)
                case .applied:
                    try? await client.ack(identity, commandId: command.id, ok: true)
                    result.handled.append(command.type)
                case .retry:
                    break // Transport or local registration failed. The server can redeliver the unacked grant.
                }
            case .locateNow:
                // Several in one drain share one fix and one upload.
                if !located {
                    locateAck = await locator.locateNow()
                    located = true
                }
                switch locateAck {
                case .ok(let fix)?:
                    try? await client.ack(identity, commandId: command.id, ok: true, detail: ["fix": fix])
                case .failed(let reason)?:
                    try? await client.ack(identity, commandId: command.id, ok: false, detail: ["reason": reason])
                case nil:
                    break // the point was not stored: no ack, so the server offers the command again in 120 s
                }
                result.handled.append(command.type)
            case .resetPin:
                let outcome = ParentPinReset.apply(command, now: serverClock?.now() ?? Date())
                switch outcome {
                case .refused(let reason):
                    try? await client.ack(identity, commandId: command.id, ok: false, detail: ["reason": reason.rawValue])
                    result.refused.append(command.type)
                case .stored, .alreadyApplied:
                    try? await client.ack(identity, commandId: command.id, ok: true)
                    result.handled.append(command.type)
                }
                if outcome == .stored { await ParentPinReset.notifyChild() }
            case .ring:
                if let error = await ring.startRing(id: command.id) {
                    try? await client.ack(identity, commandId: command.id, ok: false,
                                          detail: ["reason": error.rawValue])
                    result.refused.append(command.type)
                } else {
                    try? await client.ack(identity, commandId: command.id, ok: true)
                    result.handled.append(command.type)
                }
            case .stopRing:
                let targetId = command.payload.map { $0["ringId"] ?? "" }
                if let error = await ring.stopRing(targetId: targetId) {
                    try? await client.ack(identity, commandId: command.id, ok: false,
                                          detail: ["reason": error.rawValue])
                    result.refused.append(command.type)
                } else {
                    try? await client.ack(identity, commandId: command.id, ok: true)
                    result.handled.append(command.type)
                }
            case .shield(let set):
                // Perhaps older than the PIN. No ack: when the report arrives, the server ends an older one and lets a
                // newer one wait again. By itself it would offer it only three times.
                if unlockUnknown { continue }
                let blockAllWebContent = ShieldWebContentPolicy.blocksAllWebContent(
                    commandType: command.type,
                    set: set
                )
                let outcome = await shield.shield(set, blockAllWebContent: blockAllWebContent)
                // #2248: the parent's last word ends the time the PIN gave.
                if outcome.isApplied { set == .lock ? PinReturn.parentLocked() : PinReturn.parentSetInternet() }
                if outcome != .pending {
                    try? await client.ack(identity, commandId: command.id,
                                          ok: outcome.isApplied, detail: Self.shieldDetail(outcome))
                }
                result.handled.append(command.type)
            case .unshield(let set):
                let outcome = await shield.unshield(set)
                if outcome == .cleared { set == .lock ? PinReturn.parentUnlocked() : PinReturn.parentSetInternet() }
                if outcome != .pending {
                    try? await client.ack(identity, commandId: command.id,
                                          ok: outcome == .cleared, detail: Self.shieldDetail(outcome))
                }
                result.handled.append(command.type)
            case .unsupported:
                try? await client.ack(identity, commandId: command.id, ok: false,
                                      detail: ["reason": "not_supported", "type": command.type])
                result.refused.append(command.type)
            }
        }
        return result
    }
}

extension CommandDrainer {
    /// The ack's `detail` for a shield write: empty on a clean success, the store's own reason when it did not
    /// take, and the note when it took without a best-effort exemption (Phone, #1275).
    static func shieldDetail(_ outcome: ShieldOutcome) -> [String: String] {
        switch outcome {
        case .failed(let reason): return ["reason": reason]
        case .appliedWithNote(let note): return ["note": note]
        case .applied, .cleared, .pending: return [:]
        }
    }
}

extension CommandDrainer {
    /// iOS gives a woken app about 30 seconds to call its completion handler, and repeated overruns make it
    /// hold back later wakes. A drain chains a poll, a rule sync and the acks, each with a 30-second timeout,
    /// so the wake path drains under this deadline instead (Claude's note 2 on #382).
    public static let wakeDeadlineSeconds: Double = 25

    /// Drains, but answers by the deadline: the drain's result, or nil once `seconds` pass first. The drain is
    /// then cancelled, and it answers nil even if the work ignores the cancellation. A drain that answers
    /// first cancels the timer (Claude on #388).
    public static func drain(within seconds: Double = wakeDeadlineSeconds,
                             _ work: @escaping () async -> Result = { await drainNow() }) async -> Result? {
        let first = FirstAnswer<Result?>()
        return await withCheckedContinuation { continuation in
            first.continuation = continuation
            let drain = Task { await work() }
            let timer = Task {
                do {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                } catch {
                    return // cancelled: the drain answered first
                }
                drain.cancel()
                first.answer(nil)
            }
            Task {
                let result = await drain.value
                timer.cancel()
                first.answer(result)
            }
        }
    }
}

extension CommandDrainer {
    /// A drain because iOS woke the app for a new position. Nil without one: in front the app drains when it opens and
    /// gets its pushes at once, and beside a running drain a second one could apply an older command last.
    /// The place is taken before the work starts and given back when the work has really ended, which can be after the
    /// deadline. `drainNow` never asks for it: a push beside this drain still fetches, so no command is lost.
    public static func drainOnPosition(inBackground: Bool, within seconds: Double = wakeDeadlineSeconds,
                                       _ work: @escaping () async -> Result = { await drainNow() }) async -> Result? {
        guard inBackground, running.beginIfNone() else { return nil }
        return await drain(within: seconds) {
            defer { running.change(by: -1) }
            return await work()
        }
    }
}

/// Resumes a continuation with whichever answer comes first, once.
private final class FirstAnswer<T> {
    private let lock = NSLock()
    private var answered = false
    var continuation: CheckedContinuation<T, Never>?

    func answer(_ value: T) {
        lock.lock()
        guard !answered, let continuation else { lock.unlock(); return }
        answered = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
    }
}
