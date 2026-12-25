import Combine
import Foundation

/// #2031 "Ask for help" (ADR-0081): what the server says before the child may write. `recipients` are the people who
/// will be able to read the message, and `recipientsKey` proves to the server that the child saw exactly these.
public struct HelpScreenInfo: Decodable, Equatable {
    public struct Recipient: Decodable, Equatable {
        public let displayName: String
    }

    public let enabled: Bool
    public let recipients: [Recipient]?
    public let recipientsKey: String?
    public let maxMessageLength: Int?

    /// Usable only when it is on and every part is there: without the names nothing may be sent.
    var isUsable: Bool {
        enabled && recipients?.isEmpty == false && recipientsKey?.isEmpty == false && (maxMessageLength ?? 0) > 0
    }
}

/// One message the server has. The text is not kept on the phone, only what "Take back" needs.
public struct HelpSentMessage: Codable, Equatable, Identifiable {
    public let id: String
    public let sentAt: Date
}

public enum HelpSendOutcome: Equatable {
    case sent(id: String)
    /// The people changed since the child saw the names.
    case recipientsChanged
    case tooMany
    /// The server will not take it: switched off, no consent, or the pairing is gone.
    case refused
    /// No answer that says it was stored. It is never sent again by itself.
    case notSent
}

public enum HelpRequestPolicy {
    /// The server deletes a message after this time, so "Take back" has nothing left to do.
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    /// "Sent" needs the server's own answer with an id: a Wi-Fi login page also answers 200.
    static func outcome(status: Int, body: Data?) -> HelpSendOutcome {
        switch status {
        case 200, 201:
            struct Stored: Decodable { let id: String }
            guard let body, let stored = try? JSONDecoder().decode(Stored.self, from: body), !stored.id.isEmpty
            else { return .notSent }
            return .sent(id: stored.id)
        case 409: return .recipientsChanged
        case 429: return .tooMany
        case 400, 403, 404, 422, 428: return .refused
        default: return .notSent
        }
    }

    static func deleted(status: Int, body: Data?) -> Bool {
        struct Answer: Decodable { let deleted: Bool }
        guard status == 200, let body else { return false }
        return (try? JSONDecoder().decode(Answer.self, from: body))?.deleted == true
    }

    /// Counted as the server counts: one per Unicode scalar, so the phone never offers a message the server refuses.
    static func length(_ message: String) -> Int { trimmed(message).unicodeScalars.count }

    /// The text as the server stores it. Pasted Windows line breaks are two characters each, the server counts one.
    static func trimmed(_ message: String) -> String {
        message.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The three requests. Sending and taking back are signed with the phone's own key, like an alert.
enum HelpRequestAPI {
    static func info(_ identity: AgentIdentity) -> URLRequest {
        var request = URLRequest(url: url(identity, "recipients"))
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        return request
    }

    static func send(_ identity: AgentIdentity, message: String, clientRequestId: String, recipientsKey: String) -> URLRequest? {
        signed(identity, "internal", [
            "childId": identity.childId, "deviceId": identity.deviceId, "clientRequestId": clientRequestId,
            "recipientsKey": recipientsKey, "message": message,
        ])
    }

    static func takeBack(_ identity: AgentIdentity, requestId: String) -> URLRequest? {
        signed(identity, "internal/take-back", [
            "childId": identity.childId, "deviceId": identity.deviceId, "requestId": requestId,
        ])
    }

    private static func url(_ identity: AgentIdentity, _ path: String) -> URL {
        identity.apiBaseURL.appendingPathComponent("v1/help-requests").appendingPathComponent(path)
    }

    private static func signed(_ identity: AgentIdentity, _ path: String, _ fields: [String: String]) -> URLRequest? {
        guard let secret = identity.hmacSecret, !secret.isEmpty, let body = try? JSONEncoder().encode(fields) else { return nil }
        var request = URLRequest(url: url(identity, path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in InternalSigner.sign(secret: secret, body: body) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

/// What "Take back" needs, in the app group. Cleared with the pairing.
enum HelpSentStore {
    static let key = "help.sent"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    static func load(now: Date) -> [HelpSentMessage] {
        guard let data = defaults?.data(forKey: key),
              let all = try? JSONDecoder().decode([HelpSentMessage].self, from: data) else { return [] }
        return all.filter { now.timeIntervalSince($0.sentAt) < HelpRequestPolicy.keptFor }
    }

    static func save(_ messages: [HelpSentMessage]) {
        guard !messages.isEmpty, let data = try? JSONEncoder().encode(messages) else { return clear() }
        defaults?.set(data, forKey: key)
    }

    static func clear() { defaults?.removeObject(forKey: key) }
}

/// The clock, the pairing and the network, so the tests run without them.
@MainActor
struct HelpRequestEnvironment {
    var identity: () -> AgentIdentity? = { AgentIdentityStore.load() }
    var now: () -> Date = { Date() }
    var newId: () -> String = { UUID().uuidString.lowercased() }
    var perform: (URLRequest) async throws -> (status: Int, body: Data) = { try await AlertReporter.send($0) }
}

/// The child writes, checks and sends by hand. Nothing leaves the phone before `send()`, nothing is queued, and
/// nothing is sent again without another tap.
@MainActor
public final class HelpRequestController: ObservableObject {
    public enum Phase: Equatable {
        case loading
        /// No answer, or one that can't be used. The child can try again.
        case unavailable
        case writing
        case sending
        case sent
    }

    public enum Problem: Equatable {
        case notSent, recipientsChanged, tooMany, refused, notDeleted
    }

    public static let shared = HelpRequestController()

    @Published public internal(set) var phase: Phase = .loading
    @Published public internal(set) var problem: Problem?
    /// Whether the home screen offers the row at all. It stays hidden until the server has said yes.
    @Published public internal(set) var isOffered = false
    @Published public internal(set) var names: [String] = []
    @Published public internal(set) var maxLength = 0
    @Published public internal(set) var sentMessages: [HelpSentMessage] = []
    /// The message the child tapped "Take back" on, while the screen asks whether to delete it.
    @Published public internal(set) var askingToTakeBack: HelpSentMessage?
    /// The child's text. It lives in memory only and is dropped once it was sent.
    @Published public var message = ""
    /// Whether the page is open over the home screen.
    @Published public var isOpen = false

    var environment: HelpRequestEnvironment
    private var recipientsKey = ""
    /// The pairing everything on the screen belongs to.
    private var pairedDevice: String?
    /// The last try and its id: the same words sent again to the same people are the same message for the server.
    private var lastTry: (id: String, message: String, recipientsKey: String)?

    init(environment: HelpRequestEnvironment? = nil) {
        self.environment = environment ?? HelpRequestEnvironment()
    }

    public var length: Int { HelpRequestPolicy.length(message) }
    public var canSend: Bool { phase == .writing && !names.isEmpty && length > 0 && length <= maxLength }

    /// Asks the server whether it is on and who will read a message. A message being written stays as it is.
    public func refresh() async {
        guard phase != .sending else { return }
        guard let identity = environment.identity() else { return forget() }
        if let pairedDevice, pairedDevice != identity.deviceId { forget() }
        pairedDevice = identity.deviceId
        sentMessages = HelpSentStore.load(now: environment.now())
        let answer = try? await environment.perform(HelpRequestAPI.info(identity))
        // A send that started, or a new pairing, while this was on its way makes the answer old.
        guard phase != .sending, environment.identity()?.deviceId == identity.deviceId else { return }
        // #690: a "removed" answer is only noted here; the rules route confirms it (`DeviceRevocation`). Until then
        // the child's text stays, and `forget` runs when the pairing is really gone.
        if let answer { DeviceRevocation.handle(status: answer.status, body: answer.body) }
        guard let answer, answer.status == 200,
              let info = try? JSONDecoder().decode(HelpScreenInfo.self, from: answer.body) else {
            // The names it already has stay on the screen. If they are old, the server refuses the send.
            if names.isEmpty, phase != .sent { phase = .unavailable }
            return
        }
        guard info.isUsable else {
            isOffered = false
            names = []
            recipientsKey = ""
            if phase != .sent { phase = .unavailable }
            return
        }
        isOffered = true
        names = (info.recipients ?? []).map(\.displayName)
        recipientsKey = info.recipientsKey ?? ""
        maxLength = info.maxMessageLength ?? 0
        if phase != .sent { phase = .writing }
    }

    /// At launch and when the app comes back. If this call is the first to hear "removed", it also plans the second
    /// question (`DeviceRevocation`), and nothing of the old family stays open.
    func refreshWhileOpen(confirm: () async -> Void = { await DeviceRevocation.confirmWhileOpen() }) async {
        await refresh()
        await confirm()
        if environment.identity() == nil { forget() }
    }

    /// The child tapped Send on the screen that shows the message and the names.
    public func send() async {
        guard canSend, let identity = environment.identity() else { return }
        // Paired to another family since the names were shown: nothing goes out.
        guard identity.deviceId == pairedDevice else { return forget() }
        let text = HelpRequestPolicy.trimmed(message)
        let key = recipientsKey
        if lastTry?.message != text || lastTry?.recipientsKey != key {
            lastTry = (environment.newId(), text, key)
        }
        guard let id = lastTry?.id,
              let request = HelpRequestAPI.send(identity, message: text, clientRequestId: id, recipientsKey: key) else {
            problem = .refused
            return
        }
        problem = nil
        phase = .sending
        let answer = try? await environment.perform(request)
        let outcome = answer.map { HelpRequestPolicy.outcome(status: $0.status, body: $0.body) } ?? .notSent
        guard environment.identity()?.deviceId == identity.deviceId else { return forget() }
        switch outcome {
        case .sent(let stored):
            sentMessages = [HelpSentMessage(id: stored, sentAt: environment.now())]
                + HelpSentStore.load(now: environment.now()).filter { $0.id != stored }
            HelpSentStore.save(sentMessages)
            message = ""
            lastTry = nil
            phase = .sent
        case .recipientsChanged:
            phase = .writing
            await refresh()
            problem = .recipientsChanged
        case .tooMany: fail(.tooMany)
        case .refused: fail(.refused)
        case .notSent: fail(.notSent)
        }
    }

    /// The first tap only asks: a deleted message can't be brought back.
    public func askToTakeBack(_ sent: HelpSentMessage) { askingToTakeBack = sent }
    public func keepMessage() { askingToTakeBack = nil }

    /// The child confirmed. Deletes one message on the server. It leaves the list only when the server has confirmed it.
    public func takeBack(_ sent: HelpSentMessage) async {
        guard let identity = environment.identity(),
              let request = HelpRequestAPI.takeBack(identity, requestId: sent.id) else { return }
        askingToTakeBack = nil
        problem = nil
        let answer = try? await environment.perform(request)
        guard environment.identity()?.deviceId == identity.deviceId else { return forget() }
        guard let answer, HelpRequestPolicy.deleted(status: answer.status, body: answer.body) else {
            problem = .notDeleted
            return
        }
        sentMessages.removeAll { $0.id == sent.id }
        HelpSentStore.save(sentMessages)
    }

    /// The screen closed. An unsent text stays until the app ends, so a wrong tap doesn't lose it.
    public func close() {
        askingToTakeBack = nil
        problem = nil
        if phase == .sent { phase = names.isEmpty ? .unavailable : .writing }
    }

    /// The pairing is gone: nothing of the old family stays on the screen.
    func forget() {
        isOpen = false
        pairedDevice = nil
        isOffered = false
        names = []
        recipientsKey = ""
        maxLength = 0
        message = ""
        lastTry = nil
        problem = nil
        askingToTakeBack = nil
        sentMessages = []
        phase = .unavailable
    }

    private func fail(_ reason: Problem) {
        phase = .writing
        problem = reason
    }
}
