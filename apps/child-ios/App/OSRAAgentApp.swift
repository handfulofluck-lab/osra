import SwiftUI
import UIKit
import Combine
import FamilyControls
import FamilyShieldAgent

/// Host-app entry point for the iOS child agent (target `OSRAAgent` in `project.yml`).
///
/// The app is a thin shell: the pairing UI, the Screen Time logic and the extension
/// principal classes all live in the `FamilyShieldAgent` package, which every target links.
/// `@main` lives here rather than in the package, because a library cannot have an entry point.
@main
struct OSRAAgentApp: App {
    @UIApplicationDelegateAdaptor(OSRAAgentAppDelegate.self) private var appDelegate

    init() {
        // #732: the shield follows the language this app runs in; iOS relaunches the app after a language change.
        SharedLanguage.record()
        // #634 G1: a build locked to its server drops a pairing with any other server (an install over a dev build).
        AgentIdentityStore.clearIfNotBuiltInServer(PairingServerField.builtIn())
        // A reinstall keeps the Keychain but not the app group: drop secrets no identity owns (5.5 PR C). Runs
        // second, so the parent PIN of a pairing cleared above goes too.
        AgentIdentityStore.clearOrphanedSecrets()
        // #739: a UI test's fake identity, Debug only, applied last so the two clears above cannot remove it.
        // `UITestSeed.swift` is compiled out of Release entirely; a Release binary carrying it fails CI.
        #if DEBUG
        UITestSeed.apply()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AgentRootView()
                // Brand teal for buttons, links and toggles (Karim, 28 Nov 2026).
                .tint(BrandColors.primary)
        }
    }
}

/// APNs (5.5 PR D): registers for remote notifications, uploads the token, and drains the command queue
/// when a wake push arrives. The wake carries no command (`{"w":"1"}`, #319); the queue is read over the
/// authenticated channel. A real token needs a signed build with the push entitlement (5.1).
final class OSRAAgentAppDelegate: NSObject, UIApplicationDelegate {
    private var screenTimeObservation: AnyCancellable?
    private let screenTimeStart = ScreenTimeStart(status: { FamilyControlsAuthorizer().status })

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        SosBackgroundUploader.install() // #2030: first, so a waiting SOS is sent before anything else starts
        PinReports.sendSoon = {
            Task { if let identity = AgentIdentityStore.load() { await PinReports.flush(identity) } }
        }
        application.registerForRemoteNotifications()
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil,
                                               queue: .main) { _ in SharedLanguage.record() }
        LocationController.backgroundTask = { name, work in
            let id = UIApplication.shared.beginBackgroundTask(withName: name)
            await work()
            UIApplication.shared.endBackgroundTask(id)
        }
        // Significant-change monitoring relaunches a suspended or terminated app with `.location` (5.5 PR E):
        // the manager is recreated here and monitoring restarts, which delivers the new fix. Every launch
        // also reports the grant, so the server can refuse a locate_now the phone cannot answer.
        // ADR-0034 A6 / ADR-0037: grant uploads carry the capability report when authorization is known.
        LocationController.capabilityReport = { CapabilityReport.live(location: $0) }
        CommandDrainer.settleScreenTime = { [start = screenTimeStart] in await start.settle() }
        RuleSyncer.inForceChanged = { await LocationController.shared.reportGrant() }
        RuleSyncer.retryAfterStall = {
            // The phone may have been unpaired while iOS held the call.
            if AgentIdentityStore.load() == nil { ScreenTimeController().clearRules() }
            Task { await RuleSyncer.syncNow() }
        }
        screenTimeObservation = AuthorizationCenter.shared.$authorizationStatus
            .removeDuplicates()
            .dropFirst()
            .sink { [start = screenTimeStart] status in
                Task { @MainActor in
                    // Only an approval matters here, so a refusal is passed on as undetermined.
                    await start.statusChanged(to: status == .approved ? .approved : .notDetermined) {
                        _ = await RuleSyncer.syncNow()
                    }
                    await LocationController.shared.reportGrant()
                }
            }
        LocationController.shared.startIfAllowed()
        Task { await LocationController.shared.reportGrant() }
        Task {
            if AgentIdentityStore.load() != nil {
                await RingController.shared.resume()
            } else {
                await RingController.shared.stopForUnpair()
            }
        }
        return true
    }

    /// #2030: iOS sent a waiting SOS while the app was suspended or closed, and hands over the server's answer.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        SosBackgroundUploader.shared.handleEvents(identifier: identifier, completion: completionHandler)
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        SosController.shared.resume()
        Task { @MainActor in await LocationController.shared.reportGrant() }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await PushTokenRegistrar.register(tokenHex: PushTokenRegistrar.hex(deviceToken)) }
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        SosController.shared.resume()
        Task {
            // Under iOS's ~30 s budget for a woken app: past the deadline the drain is cancelled and the wake
            // answers .failed, and the next wake or launch drains again (the queue keeps unacked commands).
            let deadline = CommandDrainer.wakeDeadlineSeconds
            guard let result = await CommandDrainer.drain(within: deadline, {
                let drained = await CommandDrainer.drainNow()
                if drained.consentWithdrawn { await LocationController.shared.stopForConsent() }
                await LocationController.shared.flush()
                return drained
            }) else {
                completionHandler(.failed)
                return
            }
            completionHandler(result.handled.isEmpty && result.refused.isEmpty && !result.consentWithdrawn ? .noData : .newData)
        }
    }
}
