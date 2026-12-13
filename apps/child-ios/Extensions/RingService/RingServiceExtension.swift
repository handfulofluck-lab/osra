import FamilyShieldAgent
import Foundation
import os
import UserNotifications

/// #760 redesign: the notification service extension for the ring push. A physical-device row proved
/// a priority-5 background push cannot wake a locked/suspended/force-quit iPhone, so the server sends
/// a visible time-sensitive alert with a bundled sound (`ring.wav`). This extension only ensures the
/// title and body are localized and that the sound is preserved. The full ring alarm starts when the
/// app process launches. An explicitly enabled staging build can also run the read-only fetch probe.
final class RingServiceExtension: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttemptContent: UNMutableNotificationContent?
    private let probeLock = NSLock()
    private var probeDelivery: ProbeDelivery?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        probeLock.lock()
        probeDelivery = nil
        probeLock.unlock()

        let marker = request.content.userInfo["command_fetch_probe"] as? String
        let enabled = Bundle.main.object(forInfoDictionaryKey: CommandFetchProbe.buildFlag) as? String
        switch CommandFetchProbe.route(
            marker: marker, enabled: enabled == "YES", builtInServer: PairingServerField.builtIn()
        ) {
        case .passThrough:
            contentHandler(request.content)
            return
        case .probe:
            let delivery = ProbeDelivery(content: request.content, handler: contentHandler)
            probeLock.lock()
            probeDelivery = delivery
            probeLock.unlock()
            ProbeDelivery.logger.info("extension_entered")
            Task {
                let outcome = await CommandFetchProbe.run()
                delivery.finish(outcome.rawValue)
            }
            return
        case .ring:
            break
        }
        self.contentHandler = contentHandler
        bestAttemptContent = (request.content.mutableCopy() as? UNMutableNotificationContent)
        deliver(bestAttemptContent ?? UNMutableNotificationContent())
    }

    override func serviceExtensionTimeWillExpire() {
        probeLock.lock()
        let delivery = probeDelivery
        probeLock.unlock()
        if let delivery {
            delivery.finish("fetch_timed_out")
            return
        }
        deliver(bestAttemptContent ?? UNMutableNotificationContent())
    }

    /// Exactly once: the first caller wins. The delivered content always has localized title/body
    /// and a non-nil sound, so a ring push is never silent even if the server payload is unexpected.
    private func deliver(_ content: UNMutableNotificationContent) {
        guard let contentHandler else { return }
        self.contentHandler = nil
        bestAttemptContent = nil
        let language = ShieldText.resolvedLanguage()
        content.title = L10n.tr("ring_notification_title", language: language)
        content.body = L10n.tr("ring_notification_body", language: language)
        // Preserve the server-supplied bundled sound (`ring.wav`). If the payload carried no sound,
        // fall back to the default so the time-sensitive alert is still audible.
        if content.sound == nil {
            content.sound = .default
        }
        contentHandler(content)
    }
}

private final class ProbeDelivery {
    static let logger = Logger(subsystem: "com.osratech.child", category: "CommandFetchProbe")

    private let lock = NSLock()
    private let content: UNNotificationContent
    private var handler: ((UNNotificationContent) -> Void)?

    init(content: UNNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        self.content = content
        self.handler = handler
    }

    func finish(_ outcome: String) {
        lock.lock()
        let deliver = handler
        handler = nil
        lock.unlock()
        guard let deliver else { return }
        Self.logger.info("\(outcome, privacy: .public)")
        deliver(content)
    }
}
