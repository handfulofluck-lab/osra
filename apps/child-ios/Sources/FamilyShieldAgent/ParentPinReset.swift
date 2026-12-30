import Foundation
#if os(iOS)
import UserNotifications
#endif

/// #1108: `reset_pin`, a new parent PIN set from the Parent app. The rules are Android's (`ResetPinCommand.kt`).
///
/// The server checks the PIN and sends only its hash, in the exact format this app stores. Every doubt keeps the old
/// PIN and is acked `failed` with a reason the Parent app can explain. The payload is never logged: for an offline
/// search it is as good as the PIN.
public enum ParentPinReset {
    public enum Outcome: Equatable {
        case stored
        /// The same command again, because its ack was lost: the PIN and the notice stay as they are.
        case alreadyApplied
        case refused(Reason)
    }

    public enum Reason: String, Equatable {
        case invalidCommand = "invalid_command"
        case expired = "command_expired"
        case outdated = "command_outdated"
        case invalidPinHash = "invalid_pin_hash"
        case writeFailed = "pin_write_failed"
    }

    /// The last reset this phone applied, beside the PIN in the Keychain.
    struct Applied: Codable, Equatable {
        let id: String
        let issuedAtMs: Int64
    }

    static let account = "parentPin.lastReset"
    /// Two drains can hold the same command at once (a push, and the app being opened).
    private static let lock = NSLock()

    /// `now` is the server's time ([ServerClock]); the phone's own date only when the answer had none.
    public static func apply(_ command: DeviceCommand, now: Date) -> Outcome {
        guard !command.id.trimmingCharacters(in: .whitespaces).isEmpty,
              let issuedAt = command.issuedAt, let expiresAt = command.expiresAt else { return .refused(.invalidCommand) }
        guard now < expiresAt else { return .refused(.expired) }
        guard let pinHash = command.payload?["pinHash"], isPrehashed(pinHash) else { return .refused(.invalidPinHash) }

        lock.lock()
        defer { lock.unlock() }
        let applied = Applied(id: command.id, issuedAtMs: Int64((issuedAt.timeIntervalSince1970 * 1000).rounded()))
        if let last = lastApplied() {
            if last.id == applied.id { return .alreadyApplied }
            if applied.issuedAtMs <= last.issuedAtMs { return .refused(.outdated) }
        }
        guard let note = try? JSONEncoder().encode(applied) else { return .refused(.writeFailed) }
        return ParentPinStore.setPrehashed(pinHash, thenWrite: String(decoding: note, as: UTF8.self), for: account)
            ? .stored : .refused(.writeFailed)
    }

    /// Only the exact value `ParentPin.hash` writes: `pbkdf2$120000$<base64 of 16 bytes>$<base64 of 32 bytes>`.
    static func isPrehashed(_ value: String) -> Bool {
        let parts = value.split(separator: "$", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "pbkdf2", parts[1] == String(ParentPin.iterations) else { return false }
        return isBase64(parts[2], bytes: ParentPin.saltBytes) && isBase64(parts[3], bytes: ParentPin.keyBytes)
    }

    private static func isBase64(_ text: String, bytes: Int) -> Bool {
        guard let data = Data(base64Encoded: text) else { return false }
        return data.count == bytes && data.base64EncodedString() == text
    }

    private static func lastApplied() -> Applied? {
        guard let text = AgentIdentityStore.secrets.read(account) else { return nil }
        return try? JSONDecoder().decode(Applied.self, from: Data(text.utf8))
    }

    /// Tells the child, as on Android. Shown only if notifications are allowed; it never asks for them here.
    static func notifyChild() async {
        #if os(iOS)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.body = L10n.tr("pin_reset_notice")
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "pin.reset", content: content, trigger: nil))
        #endif
    }
}
