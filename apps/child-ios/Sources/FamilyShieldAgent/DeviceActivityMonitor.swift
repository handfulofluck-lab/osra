import Foundation
import os
import CryptoKit

/// Posts agent alerts to the FamilyShield backend API (spec §6.4 helper).
struct AlertReporter {

    private static let logger = Logger(subsystem: "com.osratech.child", category: "Alerts")

    /// Base URL of the FamilyShield API (no trailing slash), read from the shared app
    /// group at init; nil until the pairing flow writes `agent.apiBaseURL`.
    var apiBaseURL: URL?

    /// Per-device secret for X-FamilyShield-Signature; provisioned at device pairing and
    /// stored in the shared Keychain group (`AgentIdentityStore`).
    var hmacSecret: String?

    /// Where one attempt actually goes, and what it answered. The default is URLSession; tests replace it so the
    /// accepted/rejected path of a request can be exercised without a network.
    typealias Transport = (URLRequest, @escaping (_ statusCode: Int?, _ error: Error?) -> Void) -> Void

    static let urlSessionTransport: Transport = { request, done in
        URLSession.shared.dataTask(with: request) { _, response, error in
            done((response as? HTTPURLResponse)?.statusCode, error)
        }.resume()
    }

    var transport: Transport = AlertReporter.urlSessionTransport

    /// Creates a reporter pointing at the paired API base URL, if configured.
    init(apiBaseURL: URL? = AlertReporter.pairedApiBaseURL(), hmacSecret: String? = nil) {
        self.apiBaseURL = apiBaseURL
        self.hmacSecret = hmacSecret
    }

    /// Fires a spec-conformant alert to POST /v1/alerts/internal with retry and backoff (IOS-08).
    /// Includes deviceId in the payload so the server resolves the per-device HMAC secret (IOS-01).
    func report(
        category: String,
        severity: String = "warning",
        title: String,
        body: String,
        childId: String?,
        metadata: [String: Any] = [:],
        dedupeKey: String? = nil
    ) {
        guard let request = makeRequest(category: category, severity: severity, title: title, body: body,
                                        childId: childId, metadata: metadata, dedupeKey: dedupeKey)
        else { return }
        sendWithRetry(request: request, category: category, attemptsLeft: 3, completion: { _ in })
    }

    /// U105: the daily-limit shield's "Ask for more time". Mirrors Android's `AskParentPolicy.buildTimeRequest`
    /// exactly — same category, severity, title, body and metadata — so the parent's existing time-request card
    /// renders it, instead of a generic `app_blocked` alert. `minutes` is what the shield asks for; the iOS shield
    /// has one button and no picker, so the caller passes the value.
    /// U105, Codex's second finding: the caller learns whether the server **accepted** the ask, because the shield's
    /// "request sent" confirmation must not appear on a request that was never built or was rejected. `completion`
    /// is called once, after the last retry, with `true` only on a 2xx answer.
    func reportTimeRequest(minutes: Int, childId: String?, token: String = "shield",
                           completion: @escaping (Bool) -> Void) {
        guard let request = makeRequest(category: "app_blocked",
                                        severity: "info",
                                        title: "Screen time requested",
                                        body: "Child asked for \(minutes) more minutes of screen time",
                                        childId: childId,
                                        metadata: ["requestType": "time", "minutes": "\(minutes)", "reason": "daily_limit"],
                                        dedupeKey: "child_time_request:\(token)")
        else {
            completion(false)
            return
        }
        sendWithRetry(request: request, category: "app_blocked", attemptsLeft: 3, completion: completion)
    }

    /// Sends one alert and returns the server's status and body, once, without retrying. The same request
    /// as `report` (built by `makeRequest`), for callers that need the answer: the live API tests (5.5 A2).
    func send(
        category: String,
        severity: String = "warning",
        title: String,
        body: String,
        childId: String?,
        metadata: [String: Any] = [:]
    ) async throws -> (status: Int, body: Data) {
        guard let request = makeRequest(category: category, severity: severity, title: title, body: body,
                                        childId: childId, metadata: metadata)
        else { throw URLError(.cancelled) }
        return try await Self.send(request)
    }

    /// Sends a prepared request once and returns the status and body.
    static func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// The signed `POST /v1/alerts/internal` request, or nil when the agent is not paired. `signedAt`
    /// (Unix seconds) overrides the signing clock; only the live tests set it, to send a stale request.
    func makeRequest(
        category: String,
        severity: String = "warning",
        title: String,
        body: String,
        childId: String?,
        metadata: [String: Any] = [:],
        signedAt: Int? = nil,
        dedupeKey: String? = nil
    ) -> URLRequest? {
        guard let apiBaseURL else {
            AlertReporter.logger.error("alert '\(category)' skipped: agent.apiBaseURL missing from shared app group (agent not paired)")
            return nil
        }
        guard let childId, !childId.isEmpty else {
            AlertReporter.logger.error("alert '\(category)' skipped: childId unknown (agent not paired)")
            return nil
        }
        var payload: [String: Any] = [
            "childId": childId,
            "category": category,
            "severity": severity,
            "title": title,
            "body": body,
            "metadata": metadata,
        ]
        if let dedupeKey { payload["dedupeKey"] = dedupeKey }
        if let deviceId = AlertReporter.pairedDeviceId() {
            payload["deviceId"] = deviceId
        }
        // U105: the dedupe key lets the server collapse a repeated ask from the same shield session, the same
        // way Android's `child_time_request:<token>` does.
        if let dedupeKey, !dedupeKey.isEmpty {
            payload["dedupeKey"] = dedupeKey
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var request = URLRequest(url: apiBaseURL.appendingPathComponent("v1/alerts/internal"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData
        request.timeoutInterval = 15.0
        if let hmacSecret {
            // v2 internal signing (ADR-0014): timestamp + nonce + HMAC over "ts.nonce.body".
            let headers = InternalSigner.sign(secret: hmacSecret, body: bodyData, unixSeconds: signedAt)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        } else {
            AlertReporter.logger.warning("no HMAC secret configured; the API will reject this alert (401)")
        }
        return request
    }

    private func sendWithRetry(request: URLRequest, category: String, attemptsLeft: Int,
                               completion: @escaping (Bool) -> Void) {
        transport(request) { status, error in
            if let error {
                AlertReporter.logger.error("alert '\(category)' failed: \(error.localizedDescription)")
                if attemptsLeft > 1 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) { [self] in
                        self.sendWithRetry(request: request, category: category, attemptsLeft: attemptsLeft - 1,
                                           completion: completion)
                    }
                } else {
                    completion(false)
                }
            } else if let status, status >= 300 {
                AlertReporter.logger.error("alert '\(category)' rejected with HTTP \(status)")
                if status >= 500 && attemptsLeft > 1 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) { [self] in
                        self.sendWithRetry(request: request, category: category, attemptsLeft: attemptsLeft - 1,
                                           completion: completion)
                    }
                } else {
                    completion(false)
                }
            } else if let status, (200..<300).contains(status) {
                AlertReporter.logger.info("alert '\(category)' delivered successfully")
                completion(true)
            } else {
                // Codex's readback, case 3: an absent or out-of-range status is not acceptance. Treating "no
                // status" as success confirmed a request nobody had received.
                AlertReporter.logger.error("alert '\(category)' ended without a 2xx status")
                completion(false)
            }
        }
    }

    /// Reads the paired child id from the shared app group (written at pairing), if any.
    static func pairedChildId() -> String? {
        UserDefaults(suiteName: "group.com.osratech.child")?.string(forKey: "agent.childId")
    }

    /// Reads the paired device id from the shared app group (written at pairing), if any (IOS-01).
    static func pairedDeviceId() -> String? {
        UserDefaults(suiteName: "group.com.osratech.child")?.string(forKey: "agent.deviceId")
    }

    /// Reads the pairing API base URL from the shared app group, if any, and only when it is this build's
    /// built-in server (#634 G1): an extension never posts to a server the app would refuse.
    static func pairedApiBaseURL() -> URL? {
        AgentIdentityStore.storedServer()
    }

    /// Reads the pairing HMAC secret from the shared Keychain group (5.5 PR B), if any.
    static func pairedHmacSecret() -> String? {
        AgentIdentityStore.hmacSecret()
    }
}

#if os(iOS)
import DeviceActivity
import ManagedSettings

/// Puts a policy into the store of one bedtime or routine activity, replacing what that store held. Other stores keep
/// their shields, and shields of several stores add up.
enum RoutineShield {
    static func apply(_ policy: ShieldPolicy, to activity: String) {
        let store = ManagedSettingsStore(named: ManagedSettingsStore.Name(activity))
        switch policy {
        case .allExcept(let allowed):
            // Everything but the allowed apps. A bundle id with no token stays shielded: fails closed.
            let exceptions = Set(allowed.compactMap { Application(bundleIdentifier: $0).token })
            store.shield.applicationCategories = .all(except: exceptions)
            // And every website: the app-category shield leaves the built-in browser open (ShieldPolicy.shieldsAllWeb).
            if policy.shieldsAllWeb { store.shield.webDomainCategories = .all() }
            store.shield.applications = nil
        case .only(let blocked):
            let tokens = TokenResolver.applicationTokens(forBundleIdentifiers: blocked)
            store.shield.applications = tokens.isEmpty ? nil : tokens
            store.shield.applicationCategories = nil
            store.shield.webDomainCategories = nil
        case .none:
            store.clearAllSettings()
        }
    }
}

/// Device-activity monitor for FamilyShield (spec §6.4): applies the bedtime shield
/// when a bedtime interval starts in a routine-specific named store, and clears only that
/// routine store when it ends without unshielding parent rules (IOS-05).
///
/// #561: the monitor extension's principal class is `DeviceActivityMonitorExtension`, declared in `Extensions/Monitor`
/// as a subclass of this one, as Apple's template does. This class is `open` for that; the behaviour stays here.
open class FamilyShieldDeviceActivityMonitor: DeviceActivityMonitor {

    /// Reporter rebuilt per use so it picks up the `agent.apiBaseURL` value the pairing
    /// flow writes into the shared app group (nil until then — reports are skipped).
    private var reporter: AlertReporter { AlertReporter(hmacSecret: AlertReporter.pairedHmacSecret()) }

    /// Applies `ShieldPolicy` in a named store per activity (IOS-05), so overlapping intervals don't clobber
    /// each other and the all-day `parentRules` shields stay. Bedtime, and a routine with `allowedApps`,
    /// shield everything except the allowed apps; a routine with only `blockedApps` shields those; a routine
    /// on a day it doesn't run shields nothing (5.5 PR C).
    public override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        if PinReturn.intervalStarted(activity.rawValue) {
            PinReports.sendFromExtension()
            return
        }
        if #available(iOS 17.4, *), activity == DailyScreenTimeMonitor.activity {
            DailyScreenTimeMonitor.intervalChanged()
            return
        }
        // The day the interval starts on decides, so an overnight routine is judged by its first day.
        let weekday = Calendar.current.component(.weekday, from: Date())
        RoutineShield.apply(ShieldPolicy.current(activity: activity.rawValue, weekday: weekday), to: activity.rawValue)
    }

    /// Clears only the routine-specific named store when bedtime interval ends (IOS-05).
    /// Does NOT clear `parentRules` or other overlapping routines.
    public override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        if PinReturn.intervalEnded(activity.rawValue) { return }
        if #available(iOS 17.4, *), activity == DailyScreenTimeMonitor.activity {
            DailyScreenTimeMonitor.intervalChanged()
            return
        }
        let routineStore = ManagedSettingsStore(named: ManagedSettingsStore.Name(activity.rawValue))
        routineStore.clearAllSettings()
    }

    /// Reports a screen-time threshold breach with category "screen_time_exceeded".
    public override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        PinReturn.check()
        if #available(iOS 17.4, *), activity == DailyScreenTimeMonitor.activity,
           !DailyScreenTimeMonitor.reached(event) { return }
        reporter.report(
            category: "screen_time_exceeded",
            severity: "warning",
            title: "Screen time limit reached",
            body: "Screen time threshold reached (event \(event.rawValue), activity \(activity.rawValue)).",
            childId: AlertReporter.pairedChildId(),
            metadata: ["event": event.rawValue, "activity": activity.rawValue]
        )
    }

    /// Bundle identifiers blocked by the parent's app rules, read from the shared app-group store.
    private static func ruleBlockedBundleIdentifiers() -> [String] {
        UserDefaults(suiteName: "group.com.osratech.child")?
            .stringArray(forKey: "apps.blockedBundleIdentifiers") ?? []
    }
}
#endif
