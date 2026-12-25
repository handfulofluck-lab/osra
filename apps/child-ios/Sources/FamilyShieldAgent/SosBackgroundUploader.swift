#if os(iOS)
import Foundation
import UIKit
import os

/// #2030: a waiting SOS while OSRA Kids is suspended. An iPhone app has no timer in the background, so the request is
/// also given to iOS (a background `URLSession`), which sends it when the phone has a connection and wakes the app
/// with the answer. iOS drops these uploads if the child force-quits the app; the SOS is then sent at the next open.
public final class SosBackgroundUploader: NSObject, URLSessionDataDelegate {
    public static let shared = SosBackgroundUploader()
    static let sessionIdentifier = "com.osratech.child.sos"
    private static let logger = Logger(subsystem: "com.osratech.child", category: "SOS")

    /// Delegate calls arrive on the main queue, so these are only touched there.
    private var bodies: [Int: Data] = [:]
    private var working: [Task<Void, Never>] = []
    private var onEventsHandled: (() -> Void)?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = SosDeliveryPolicy.giveUpAfter
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    /// Connects the controller to iOS and sends whatever is still waiting. The host app calls it at every launch.
    @MainActor
    public static func install() {
        let controller = SosController.shared
        controller.environment.deviceModel = UIDevice.current.model
        controller.environment.beginBackground = Self.beginBackground
        controller.environment.scheduleBackground = { SosBackgroundUploader.shared.schedule($0, after: $1) }
        controller.environment.cancelBackground = { SosBackgroundUploader.shared.cancel($0) }
        controller.environment.sweepBackground = { SosBackgroundUploader.shared.sweep() }
        SosPendingStore.onCleared = { Task { @MainActor in SosController.shared.pairingCleared() } }
        _ = shared.session // recreated at launch, or iOS cannot hand over the answers it holds
        controller.resume()
    }

    /// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    @MainActor
    public func handleEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else { return completion() }
        onEventsHandled = completion
        _ = session
    }

    func schedule(_ record: SosRecord, after delay: TimeInterval) {
        guard var request = record.request(), let body = request.httpBody, let file = SosUploadFiles.app.url(record.dedupeKey) else { return }
        do {
            // Readable while the phone is locked, after its first unlock: iOS reads it when it sends.
            try body.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Self.logger.error("sos upload file not written: \(error.localizedDescription, privacy: .public)")
            return
        }
        request.httpBody = nil // a background upload takes its body from the file
        let upload = session.uploadTask(with: request, fromFile: file)
        upload.taskDescription = record.dedupeKey
        upload.earliestBeginDate = Date().addingTimeInterval(delay)
        // One upload per SOS: the new one carries the newer signature.
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == record.dedupeKey && task.taskIdentifier != upload.taskIdentifier {
                task.cancel()
            }
            upload.resume()
        }
    }

    private func cancel(_ key: String) {
        SosUploadFiles.app.remove(key)
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == key { task.cancel() }
        }
    }

    /// Cancels every upload and deletes every file whose SOS is no longer saved: unpaired or paired anew, also when
    /// the app was closed in between.
    @MainActor
    func sweep() {
        if !UIApplication.shared.isProtectedDataAvailable, SosUploadFiles.app.areLocked { return }
        SosUploadFiles.app.removeAll(except: Set(SosPendingStore.load().map(\.dedupeKey)))
        session.getAllTasks { tasks in
            // Read again here: an SOS pressed in the meantime is saved before iOS gets it.
            let saved = Set(SosPendingStore.load().map(\.dedupeKey))
            for task in tasks where !saved.contains(task.taskDescription ?? "") { task.cancel() }
        }
    }

    /// The SOS keys iOS still holds. For the tests.
    @MainActor
    func waitingKeys() async -> [String] {
        await session.allTasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(\.taskDescription)
    }

    // MARK: - URLSession

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        bodies[dataTask.taskIdentifier, default: Data()].append(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let body = bodies.removeValue(forKey: task.taskIdentifier)
        guard let key = task.taskDescription, (error as? URLError)?.code != .cancelled else { return }
        let status = error == nil ? (task.response as? HTTPURLResponse)?.statusCode : nil
        let outcome = SosDeliveryPolicy.outcome(status: status, body: body)
        working.append(Task { @MainActor in await SosController.shared.backgroundFinished(key, outcome) })
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let tasks = working
        let completion = onEventsHandled
        working = []
        onEventsHandled = nil
        Task { @MainActor in
            for task in tasks { await task.value }
            completion?()
        }
    }

    // MARK: - Time to finish

    @MainActor
    private final class BackgroundTime {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    @MainActor
    private static func beginBackground() -> (@MainActor () -> Void) {
        let time = BackgroundTime()
        // iOS ends an app that does not give the time back, so its deadline does.
        time.id = UIApplication.shared.beginBackgroundTask(withName: "sos") {
            MainActor.assumeIsolated { time.end() }
        }
        return { time.end() }
    }
}
#endif
