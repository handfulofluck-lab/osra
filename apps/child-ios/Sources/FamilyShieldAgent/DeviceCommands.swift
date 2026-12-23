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

    public init(id: String, type: String, payload: [String: String]? = nil) {
        self.id = id
        self.type = type
        self.payload = payload
        self.bonusGrant = nil
    }

    private enum CodingKeys: String, CodingKey { case id, type, payload, ts }

    private struct BonusPayload: Decodable {
        let minutes: Int
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        if container.contains(.payload) {
            // A malformed payload is not an absent ring target.
            payload = (try? container.decode([String: String].self, forKey: .payload)) ?? ["ringId": "\u{0}"]
        } else {
            payload = nil
        }
        guard type == "bonus_time",
              let bonus = try? container.decode(BonusPayload.self, forKey: .payload), bonus.minutes > 0,
              let timestamp = try? container.decode(String.self, forKey: .ts),
              let issuedAt = Self.bonusIssuedAt(timestamp) else {
            bonusGrant = nil
            return
        }
        bonusGrant = DailyScreenTimeGrant(id: id, minutes: bonus.minutes, issuedAt: issuedAt)
    }

    private static func bonusIssuedAt(_ timestamp: String) -> Date? {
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
    case ring
    case stopRing
    /// #1089: shield (or clear) a Screen Time store — a device lock, or the apps-and-websites pause.
    case shield(ShieldSet)
    case unshield(ShieldSet)
    /// Not something this agent can do; acked `failed` with the reason.
    case unsupported

    /// Refused while protection is off. What lets go of the phone always runs.
    var needsProtection: Bool {
        switch self {
        case .ring: return !RuleStore.servicePaused() // #2024: ringing goes on while the plan is paused
        case .shield, .locateNow, .bonusTime: return true
        case .syncRules, .consentRevoked, .stopRing, .unshield, .unsupported: return false
        }
    }

    public static func forType(_ type: String) -> CommandAction {
        switch type {
        case "rules_updated", "consent_granted": return .syncRules
        case "consent_revoked": return .consentRevoked
        case "bonus_time": return .bonusTime
        case "locate_now": return .locateNow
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

    public init(commands: [DeviceCommand], serverHasPushToken: Bool = true) {
        self.commands = commands
        self.serverHasPushToken = serverHasPushToken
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
        /// #690: `401 device_revoked`, the parent removed this phone.
        case deviceRevoked
        /// 428: the kind of end when it carries the server's mark (`ProtectionEnd`), and the commands that let go.
        case monitoringOff(ProtectionEnd.Kind?, releaseCommands: [DeviceCommand])
    }

    /// The only commands taken from a 428: the server's `SAFE_DIRECTION_COMMANDS`. They let go of the phone and switch
    /// nothing on.
    private static let releaseTypes: Set<String> = ["unlock", "resume", "resume_internet", "sos_clear", "stop_ring"]

    private struct ReleaseCommands: Decodable {
        let releaseCommands: [DeviceCommand]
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
        // `release=1`: this build runs the commands inside a 428, so the server may hand them out. A peek runs none.
        queryItems.append(URLQueryItem(name: claim ? "release" : "peek", value: "1"))
        components?.queryItems = queryItems
        guard let url = components?.url else { throw CommandError.unusableResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if DeviceRevocation.isRevoked(status: status, body: data) { throw CommandError.deviceRevoked }
        if status == 428 {
            let waiting = (try? JSONDecoder().decode(ReleaseCommands.self, from: data))?.releaseCommands ?? []
            throw CommandError.monitoringOff(ProtectionEnd.kind(status: status, body: data),
                                             releaseCommands: waiting.filter { Self.releaseTypes.contains($0.type) })
        }
        guard status == 200 else { throw CommandError.httpError(status: status) }
        guard let commands = try? JSONDecoder().decode([DeviceCommand].self, from: data) else {
            throw CommandError.unusableResponse
        }
        let pushToken = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Push-Token")
        return CommandPoll(commands: commands, serverHasPushToken: pushToken != "none")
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

public enum CommandDrainer {
    private static let logger = Logger(subsystem: "com.osratech.child", category: "Commands")

    public struct Result: Equatable {
        public var handled: [String] = []
        public var refused: [String] = []
        /// The poll answered 428: consent was withdrawn, and the rules were synced (and so cleared).
        public var consentWithdrawn = false
        /// #690: the poll answered `device_revoked`; the phone was unpaired and nothing else ran.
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
        var result = Result()
        guard let identity = AgentIdentityStore.load() else { return result }
        let commands: [DeviceCommand]
        do {
            let poll = try await client.poll(identity)
            commands = poll.commands
            if !poll.serverHasPushToken {
                // #383: without a token on file the server cannot wake this phone; heal it on this drain.
                let resent = await PushTokenRegistrar.resendAfterServerCleared(session: tokenSession)
                result.pushTokenResent = resent == .uploaded
            }
        } catch CommandClient.CommandError.deviceRevoked {
            DeviceRevocation.unpair()
            result.deviceRevoked = true
            return result
        } catch CommandClient.CommandError.monitoringOff(let kind, let waiting) {
            // ADR-0008 §2b. A real end is enough here: the phone is let go even if the rule sync below fails. Without
            // the mark the ring and the location stop, and the rules stay.
            if let kind { ProtectionEnd.release(identity, kind: kind, stopRing: false) }
            result.consentWithdrawn = true
            for command in waiting {
                await letGo(command, identity: identity, client: client, ring: ring, shield: shield, result: &result)
            }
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
        // The server answers again after an end: the rules come first, and only they switch protection on.
        if ProtectionEnd.isOff(identity) { firstSync = await sync() }
        for command in commands {
            let action = CommandAction.forType(command.type)
            if ProtectionEnd.isOff(identity), action.needsProtection {
                try? await client.ack(identity, commandId: command.id, ok: false,
                                      detail: ["reason": "protection_ended"])
                result.refused.append(command.type)
                continue
            }
            switch action {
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
            case .ring:
                if let error = await ring.startRing(id: command.id) {
                    try? await client.ack(identity, commandId: command.id, ok: false,
                                          detail: ["reason": error.rawValue])
                    result.refused.append(command.type)
                } else {
                    try? await client.ack(identity, commandId: command.id, ok: true)
                    result.handled.append(command.type)
                }
            case .stopRing, .unshield, .unsupported:
                await letGo(command, identity: identity, client: client, ring: ring, shield: shield, result: &result)
            case .shield(let set):
                let outcome = await shield.shield(set)
                try? await client.ack(identity, commandId: command.id,
                                      ok: outcome.isApplied, detail: Self.shieldDetail(outcome))
                result.handled.append(command.type)
            }
        }
        return result
    }

    /// Stop ring, Unlock and Resume run whether protection is on or off. What this agent can't do (`sos_clear`) is acked
    /// as such, so that the server does not send it again.
    private static func letGo(_ command: DeviceCommand, identity: AgentIdentity, client: CommandClient,
                              ring: RingCommandHandling, shield: DeviceShielding, result: inout Result) async {
        switch CommandAction.forType(command.type) {
        case .stopRing:
            let targetId = command.payload.map { $0["ringId"] ?? "" }
            if let error = await ring.stopRing(targetId: targetId) {
                try? await client.ack(identity, commandId: command.id, ok: false, detail: ["reason": error.rawValue])
                result.refused.append(command.type)
            } else {
                try? await client.ack(identity, commandId: command.id, ok: true)
                result.handled.append(command.type)
            }
        case .unshield(let set):
            let outcome = await shield.unshield(set)
            try? await client.ack(identity, commandId: command.id,
                                  ok: outcome == .cleared, detail: shieldDetail(outcome))
            result.handled.append(command.type)
        default:
            try? await client.ack(identity, commandId: command.id, ok: false,
                                  detail: ["reason": "not_supported", "type": command.type])
            result.refused.append(command.type)
        }
    }
}

extension CommandDrainer {
    /// The ack's `detail` for a shield write: empty on a clean success, the store's own reason when it did not
    /// take, and the note when it took without a best-effort exemption (Phone, #1275).
    static func shieldDetail(_ outcome: ShieldOutcome) -> [String: String] {
        switch outcome {
        case .failed(let reason): return ["reason": reason]
        case .appliedWithNote(let note): return ["note": note]
        case .applied, .cleared: return [:]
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
