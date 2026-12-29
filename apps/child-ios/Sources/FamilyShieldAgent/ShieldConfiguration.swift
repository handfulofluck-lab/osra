import Foundation

#if os(iOS)
import UIKit
import ManagedSettings
import ManagedSettingsUI
import os

private func primaryShieldTap() -> ShieldTapPolicy.Tap {
    let iOSCanOpenParentalControlsApp: Bool
    if #available(iOS 26.5, *) {
        iOSCanOpenParentalControlsApp = true
    } else {
        iOSCanOpenParentalControlsApp = false
    }
    let shield = ShieldSet.lock.store.shield
    return ShieldTapPolicy.primaryTap(
        commandLockActive: shield.applicationCategories != nil && shield.webDomainCategories != nil,
        iOSCanOpenParentalControlsApp: iOSCanOpenParentalControlsApp
    )
}

/// Shield appearance for FamilyShield block screens (spec §6.3): the title, the window line (#511) and the
/// "Request access" / "Exit to Home screen" buttons, in English or Arabic.
///
/// #561: the extension's principal class is `ShieldConfigurationExtension`, declared in
/// `Extensions/ShieldConfiguration` as a subclass of this one (iOS could not load an `@objc`-renamed class from the
/// package on the device: `ExtensionError Code=0`). This class is `open` so that subclass can exist; the behaviour stays here, under test.
open class FamilyShieldConfigurationDataSource: ShieldConfigurationDataSource {

    private static let logger = Logger(subsystem: "com.osratech.child", category: "Shield")

    /// Shield configuration shown when an application is blocked.
    public override func configuration(shielding application: Application) -> ShieldConfiguration {
        Self.makeConfiguration(Self.textAndRecord(bundleIdentifier: application.bundleIdentifier,
                                                  targets: [application.token.map { ShieldTargetKey.make("app", $0) }]))
    }

    /// Shield configuration shown when a website is blocked. The web filter is not a window, so no line.
    public override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        Self.makeConfiguration(Self.textAndRecord(bundleIdentifier: nil,
                                                  targets: [webDomain.token.map { ShieldTargetKey.make("web", $0) }]))
    }

    /// ADR-0037: an app shielded through a blocked group's category gets the same OSRA shield.
    ///
    /// Codex's readback, case 1: a category is shared by every item in it, so two items with different causes
    /// would overwrite each other's entry and the last one drawn would decide the tap. The **item's** own key
    /// carries the real cause; the **category** key is filed as "no daily limit", which makes a category-only
    /// tap ask for access. That is the weaker of the two possible mistakes: it can under-ask for time, it can
    /// never send a time request for a shield that was showing Bedtime.
    public override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
        Self.makeConfiguration(Self.textAndRecord(bundleIdentifier: application.bundleIdentifier,
                                                  targets: [application.token.map { ShieldTargetKey.make("app", $0) }],
                                                  categoryTargets: [category.token.map { ShieldTargetKey.make("category", $0) }]))
    }

    /// ADR-0037: a website shielded through a blocked group's category.
    public override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration {
        Self.makeConfiguration(Self.textAndRecord(bundleIdentifier: nil,
                                                  targets: [webDomain.token.map { ShieldTargetKey.make("web", $0) }],
                                                  categoryTargets: [category.token.map { ShieldTargetKey.make("category", $0) }]))
    }

    /// U105, Codex's first finding: resolve the cause **once**, record it against **this shield's** targets, and render
    /// the text from the same answer — so a shield reading "Blocked by Bedtime" can never send a time request, and a
    /// configuration drawn for another app cannot change what this one's tap does.
    ///
    /// An app configured through a category is filed under both tokens because iOS may raise the tap as either.
    private static func textAndRecord(bundleIdentifier: String?, targets: [String?],
                                      categoryTargets: [String?] = []) -> ShieldText {
        DailyLimitRequestStore.clearIfStale()
        let resetsAt = dailyLimitResetsAt()
        let sent = resetsAt.flatMap {
            DailyLimitRequestStore.recordedResetsAt(matching: $0,
                                                    childId: AlertReporter.pairedChildId(),
                                                    deviceId: AlertReporter.pairedDeviceId())
        }
        let resolved = ShieldText.resolve(bundleIdentifier: bundleIdentifier,
                                          dailyLimitResetsAt: resetsAt,
                                          requestSentResetsAt: sent)
        // Codex's readback, round 3: the category overload is also how a category-wide daily shield is configured
        // (DailyScreenTime.swift:251–259), so forcing every category configuration to the access situation removed
        // the time-request action from the normal daily shield and dropped the Bedtime/routine line. The situation
        // resolved here is used for the text *and* recorded for every target of this shield, so what it says and
        // what its tap does still come from one answer.
        let situation = resolved
        let appKeys = targets.compactMap { $0 }
        let categoryKeys = categoryTargets.compactMap { $0 }
        var failure: ShieldCauseStore.Failure?
        for target in appKeys + categoryKeys {
            // Every target of this shield is filed with the same cause the text shows.
            if let failed = ShieldCauseStore.recordFailure(situation, for: [target]) { failure = failed }
        }
        let isDaily: Bool
        switch situation {
        case .dailyLimit, .dailyLimitRequestSent: isDaily = true
        case .window: isDaily = false
        }
        // #1787 device row: which tokens this shield could be tapped on, and whether the record landed. Kinds and
        // counts only — never a token, a bundle identifier or a child or device id.
        logger.info("shield_cause drawn daily=\(isDaily, privacy: .public) app_keys=\(appKeys.count, privacy: .public) category_keys=\(categoryKeys.count, privacy: .public) recorded=\(failure == nil, privacy: .public) failure=\(failure?.rawValue ?? "none", privacy: .public)")
        return ShieldText.make(situation: situation, language: ShieldText.resolvedLanguage())
    }

    /// U105: how many minutes the shield asks for. The iOS shield has one button and no picker, so this is a fixed
    /// ask; 15 matches the shortest Android option (`+15 min`).
    static let dailyLimitRequestMinutes = 15

    /// U105: the daily limit's reset time when the limit is what holds the shield, nil when it is not. The limit is
    /// not a window, so it is only offered to `ShieldText` when nothing else explains the shield.
    static func dailyLimitResetsAt(now: Date = Date()) -> Date? {
        // The daily limit is iOS 17.4+ (`DailyScreenTimeMonitor`), so an older phone simply has no limit to name.
        guard #available(iOS 17.4, *) else { return nil }
        // #1607: the monitor holds its writer lock while it publishes the shield, so this read must not queue
        // behind it — it reads the atomically saved snapshot instead.
        return DailyScreenTimeMonitor.dailyLimitResetsAt(now: now)
    }

    /// #511: the text comes from `ShieldText`, in the phone's language. Our own rules (bedtime, the routines)
    /// sit in the shared app group, so the extension can name the window holding the app and when it ends; with
    /// no window it shows the title alone.
    private static func makeConfiguration(_ text: ShieldText) -> ShieldConfiguration {
        let language = ShieldText.resolvedLanguage()
        let primaryButton = text.primaryButtonLabel(for: primaryShieldTap(), language: language)
        #if DEBUG
        // #654 device row: what the extension process is told about languages, to confirm the cause.
        let preferred = ShieldText.freshPreferredLanguages().joined(separator: ",")
        let standard = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String] ?? []).joined(separator: ",")
        let bundle = Bundle.main.preferredLocalizations.joined(separator: ",")
        let stored = SharedLanguage.stored() ?? "none"
        let chosen = language
        logger.debug("shield_language preferred=\(preferred, privacy: .public) standard=\(standard, privacy: .public) locale=\(Locale.current.identifier, privacy: .public) bundle=\(bundle, privacy: .public) stored=\(stored, privacy: .public) chosen=\(chosen, privacy: .public)")
        #endif
        return ShieldConfiguration(
            backgroundBlurStyle: nil,
            backgroundColor: nil,
            icon: OsraMark.tile,
            title: ShieldConfiguration.Label(text: text.title, color: .label),
            subtitle: text.subtitle.map { ShieldConfiguration.Label(text: $0, color: .secondaryLabel) },
            primaryButtonLabel: ShieldConfiguration.Label(text: primaryButton, color: Self.color(ShieldPalette.buttonLabel)),
            primaryButtonBackgroundColor: Self.color(ShieldPalette.buttonBackground),
            secondaryButtonLabel: ShieldConfiguration.Label(text: text.secondaryButton, color: .label)
        )
    }

    /// A fixed colour, the same in light and dark.
    private static func color(_ value: ShieldPalette.RGB) -> UIColor {
        UIColor(red: value.red, green: value.green, blue: value.blue, alpha: 1)
    }
}

/// Handles taps on FamilyShield shield buttons (spec §6.3): "Request access" keeps the shield and notifies the
/// parent; "Exit to Home screen" closes the blocked app and is only counted (#602, `ShieldTapPolicy`).
///
/// #561: subclassed by `ShieldActionExtension` in `Extensions/ShieldAction`, the extension's principal class.
open class FamilyShieldShieldActionDelegate: ShieldActionDelegate {

    private let reporter = AlertReporter(hmacSecret: AlertReporter.pairedHmacSecret())

    /// DEBUG only: which handler iOS actually raised the tap on, and what the store knows for that target.
    ///
    /// Codex's round-4 readback, case 1, has one question left that source cannot answer: for a category-wide daily
    /// shield, does the tap arrive with an application token or a category token? One handset minute settles it if
    /// the device says which one it used, so this logs exactly that and nothing else — no query, no contact, no
    /// identifier beyond the target's own kind.
    private static let logger = Logger(subsystem: "com.osratech.child", category: "ShieldAction")

    /// Handles a shield action raised for a blocked application.
    public override func handle(
        action: ShieldAction,
        for application: ApplicationToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, target: ShieldTargetKey.make("app", application), completionHandler: completionHandler)
    }

    /// Handles a shield action raised for a blocked website.
    public override func handle(
        action: ShieldAction,
        for webDomain: WebDomainToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, target: ShieldTargetKey.make("web", webDomain), completionHandler: completionHandler)
    }

    /// ADR-0037: a tap on the shield of an app blocked through a group's category; Request access works the same.
    public override func handle(
        action: ShieldAction,
        for category: ActivityCategoryToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, target: ShieldTargetKey.make("category", category),
                otherStoreShieldsTarget: { Self.otherStoreShields(category: category) },
                completionHandler: completionHandler)
    }

    /// #1787: whether an OSRA store other than the daily limit shields `category`: the parent's rules, app groups,
    /// Lock or Pause internet. Bedtime and routines are covered by `ShieldText.anyWindowActive`. An unknown policy
    /// counts as "shields it", so the tap never invents a time request.
    static func otherStoreShields(category: ActivityCategoryToken) -> Bool {
        let names = [ScreenTimeController.rulesStoreName, ScreenTimeController.groupsStoreName]
            + ShieldSet.allCases.map(\.name)
        for name in names {
            guard let policy = ManagedSettingsStore(named: name).shield.applicationCategories else { continue }
            switch policy {
            case .all:
                return true
            case .specific(let tokens, _):
                if tokens.contains(category) { return true }
            case .none:
                continue
            @unknown default:
                return true
            }
        }
        return false
    }

    /// Routes the tap through `ShieldTapPolicy` (#602): Request access alerts the parent and keeps the shield;
    /// Exit to Home closes the app, is counted, and sends nothing.
    private func respond(to action: ShieldAction, target: String,
                         otherStoreShieldsTarget: () -> Bool = { true },
                         completionHandler: (ShieldActionResponse) -> Void) {
        let tap: ShieldTapPolicy.Tap
        switch action {
        case .primaryButtonPressed: tap = primaryShieldTap()
        case .secondaryButtonPressed: tap = .exitHome
        default: tap = .other
        }
        if #available(iOS 26.5, *), tap == .openOSRA {
            completionHandler(.openParentalControlsApp)
            return
        }
        let outcome = ShieldTapPolicy.outcome(tap)
        // #1787: decided on the tap side (`ShieldTapCause`): a recorded row wins, otherwise the daily limit is
        // derived only when nothing else can be holding the screen.
        let kind = String(target.prefix(while: { $0 != ":" }))
        let decision = ShieldTapCause.timeRequestResetsAt(
            target: target, handler: kind,
            dailyLimitResetsAt: FamilyShieldConfigurationDataSource.dailyLimitResetsAt(),
            anyWindowActive: ShieldText.anyWindowActive(now: Date(), timeZone: .current,
                                                        bedtimeStart: RuleStore.bedtimeStart(),
                                                        bedtimeEnd: RuleStore.bedtimeEnd(),
                                                        routines: RuleStore.routineSchedules()),
            otherStoreShieldsTarget: otherStoreShieldsTarget)
        // #1279 / #1787 device row, in every build: the handler kind, whether it asks for time, and where that
        // answer came from ('recorded', 'derived' or 'none'). Kinds only — never a token or an id.
        Self.logger.info("shield_tap handler=\(kind, privacy: .public) action=\(String(describing: action), privacy: .public) time=\(decision.resetsAt != nil, privacy: .public) source=\(decision.source.rawValue, privacy: .public)")
        // #744: one request per target every few minutes; further taps keep the shield and send nothing.
        if outcome.alertsParent,
           ShieldTapPolicy.shouldSendRequest(target: target, defaults: UserDefaults(suiteName: AgentIdentityStore.suiteName)) {
            // U105: when the daily limit is what holds the shield, the tap asks for time the way Android does, so
            // the parent's time-request card renders it rather than a generic access alert.
            // U105, Codex's findings: the tap follows the cause the shield was **drawn** with, not a fresh guess,
            // and a sent request is recorded against its reset so the next configuration shows the confirmation.
            if let resetsAt = decision.resetsAt {
                ShieldTimeRequest.send(resetsAt: resetsAt, childId: AlertReporter.pairedChildId(),
                                       deviceId: AlertReporter.pairedDeviceId()) { done in
                    // Case 2: the key names the window it belongs to, so retries inside one day collapse on the
                    // server while tomorrow's ask is a new request and is not swallowed by today's dedupe.
                    reporter.reportTimeRequest(minutes: FamilyShieldConfigurationDataSource.dailyLimitRequestMinutes,
                                               childId: AlertReporter.pairedChildId(),
                                               token: "shield:\(Int(resetsAt.timeIntervalSince1970))",
                                               completion: done)
                }
            } else {
                reporter.report(
                    category: "app_blocked",
                    title: "Child asked for access",
                    body: ShieldTapPolicy.requestAccessAlertBody,
                    childId: AlertReporter.pairedChildId()
                )
            }
        }
        if outcome.countsDismissal {
            ShieldTapPolicy.countDismissal(in: UserDefaults(suiteName: AgentIdentityStore.suiteName))
        }
        // NOTE: .close dismisses the shield and closes the blocked app; a true
        // "allow once" flow would clear the store shield before responding.
        completionHandler(outcome.closesApp ? .close : .none)
    }
}
#endif
