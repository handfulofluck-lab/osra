import Foundation

/// What the iPhone block screen says (#511): the title, the window line and the button labels, in English or
/// Arabic. Pure, so the SwiftPM tests reach it; the Shield Configuration extension only calls `current`.
///
/// Android parity (#496, #502): the line names the window holding the app and when it ends ("Blocked by
/// Bedtime until 07:00"), and nothing at all when no window holds it. An app the parent blocked outright is the
/// rule itself, not a window, so it gets no line, as `RuleEngine.evaluateWithReason` answers on Android.
public struct ShieldText: Equatable {
    public var title: String
    /// The window line, or nil when no window holds the app.
    public var subtitle: String?
    /// The primary action is Request access or, on supported command shields, Open OSRA Kids.
    public var primaryButton: String
    /// "Close app" (U10, was "Exit to Home screen"): closes the blocked app.
    public var secondaryButton: String

    /// The windows the iPhone enforces: bedtime, school hours and the routines (`ScreenTimeController.applyRules`).
    public enum Window: Equatable {
        case bedtime(endsAt: String)
        case school(endsAt: String)
        case routine(name: String, endsAt: String)
    }

    /// What holds the shield up (#1278): a window, or the child's own daily limit being used up. A limit is not
    /// a window — nothing ends it but the day changing or the parent granting more time — so it is its own case.
    public enum Situation: Equatable {
        case window(Window?)
        /// U105: the daily limit is spent; `resetsAt` is when the day turns over.
        case dailyLimit(resetsAt: Date)
        /// U105: the same shield after the child tapped "Ask for more time".
        case dailyLimitRequestSent(resetsAt: Date)
    }

    /// First Strong Isolate and Pop Directional Isolate (the #506 ruling): an English routine name or the time
    /// inside the Arabic line keeps its own direction and does not reorder the sentence around it.
    static let fsi = "\u{2068}"
    static let pdi = "\u{2069}"

    /// The window that holds `bundleIdentifier` at `now`, read on the clock of `timeZone`. Mirrors
    /// `ShieldPolicy.decide` and Android's order: an explicit block is no window; routines are read before
    /// bedtime; an always-allowed or essential app is held by nothing.
    ///
    /// A routine's weekday is the day it started on, so 01:00 inside a 22:00–02:00 routine counts the day before.
    public static func activeWindow(bundleIdentifier: String?, now: Date, timeZone: TimeZone,
                                    bedtimeStart: String?, bedtimeEnd: String?,
                                    routines: [RuleStore.RoutineSchedule], blocked: [String],
                                    alwaysAllowed: [String], allowed: [String]) -> Window? {
        // A website shield comes from the web filter, which is not a window.
        guard let app = bundleIdentifier else { return nil }
        if blocked.contains(app) { return nil }
        let everywhere = Set(alwaysAllowed + allowed + ShieldPolicy.essentialApps)
        if everywhere.contains(app) { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: now)
        guard let hour = parts.hour, let minute = parts.minute, let weekday = parts.weekday else { return nil }
        let nowMinutes = hour * 60 + minute
        let yesterday = weekday == 1 ? 7 : weekday - 1

        for routine in routines {
            guard let start = minutes(routine.startTime), let end = minutes(routine.endTime),
                  let startedOn = startDay(now: nowMinutes, start: start, end: end, today: weekday, yesterday: yesterday),
                  routine.swiftWeekdays.contains(startedOn) else { continue }
            let holds = routine.blocksIphone ?? (routine.allowedApps.isEmpty
                ? routine.blockedApps.contains(app)
                : !routine.allowedApps.contains(app))
            if holds {
                return routine.isSchoolHours == true
                    ? .school(endsAt: routine.endTime) : .routine(name: routine.name, endsAt: routine.endTime)
            }
        }

        if let startText = bedtimeStart, let endText = bedtimeEnd,
           let start = minutes(startText), let end = minutes(endText),
           startDay(now: nowMinutes, start: start, end: end, today: weekday, yesterday: yesterday) != nil {
            return .bedtime(endsAt: endText)
        }
        return nil
    }

    /// #1787: whether a time window (any routine, or bedtime) is running right now for **some** app.
    ///
    /// The tap side does not know the app, so it cannot ask `activeWindow`. When nothing is running at all, a
    /// window cannot be what the shield shows; when anything is, the tap must not assume the daily limit.
    public static func anyWindowActive(now: Date, timeZone: TimeZone, bedtimeStart: String?, bedtimeEnd: String?,
                                       routines: [RuleStore.RoutineSchedule]) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: now)
        // Unknown time: assume a window may hold the app, so the tap never invents a time request.
        guard let hour = parts.hour, let minute = parts.minute, let weekday = parts.weekday else { return true }
        let nowMinutes = hour * 60 + minute
        let yesterday = weekday == 1 ? 7 : weekday - 1
        for routine in routines where routine.blocksIphone != false {
            guard let start = minutes(routine.startTime), let end = minutes(routine.endTime),
                  let startedOn = startDay(now: nowMinutes, start: start, end: end, today: weekday, yesterday: yesterday),
                  routine.swiftWeekdays.contains(startedOn) else { continue }
            return true
        }
        if let startText = bedtimeStart, let endText = bedtimeEnd,
           let start = minutes(startText), let end = minutes(endText),
           startDay(now: nowMinutes, start: start, end: end, today: weekday, yesterday: yesterday) != nil {
            return true
        }
        return false
    }

    /// The screen's text for `window` in `language` (any code in `SharedLanguage.supportedLanguages`; anything else falls back to English).
    public static func make(window: Window?, language: String) -> ShieldText {
        let table = strings(for: language)
        var subtitle: String?
        if let window {
            let label: String
            let endsAt: String
            switch window {
            case .bedtime(let end):
                label = table("block_window_bedtime")
                endsAt = end
            case .school(let end):
                label = table("block_window_school")
                endsAt = end
            case .routine(let name, let end):
                // The routine's name exactly as the parent typed it; a blank one has nothing to show, as on Android.
                label = name.trimmingCharacters(in: .whitespaces).isEmpty ? "" : name
                endsAt = end
            }
            if !label.isEmpty {
                subtitle = String(format: table("block_window_line"), fsi + label + pdi, fsi + endsAt + pdi)
            }
        }
        return ShieldText(title: table("block_title_blocked"), subtitle: subtitle,
                          primaryButton: table("block_request_access"), secondaryButton: table("block_exit_home"))
    }

    static func openOSRAButton(language: String) -> String {
        strings(for: language)("block_open_osra")
    }

    func primaryButtonLabel(for tap: ShieldTapPolicy.Tap, language: String) -> String {
        tap == .openOSRA ? Self.openOSRAButton(language: language) : primaryButton
    }

    /// U105: the shield's text for a [`Situation`], including the daily limit. The reset time is formatted as a
    /// Latin-digit `HH:mm` and isolated with FSI/PDI exactly like `endsAt` in `block_window_line`, so the Arabic
    /// line never picks up Arabic-Indic digits from the phone's locale.
    public static func make(situation: Situation, language: String,
                            timeZone: TimeZone = .current) -> ShieldText {
        let table = strings(for: language)
        switch situation {
        case .window(let window):
            return make(window: window, language: language)
        case .dailyLimit(let resetsAt), .dailyLimitRequestSent(let resetsAt):
            let clock = fsi + clockTime(resetsAt, timeZone: timeZone) + pdi
            let resetLine = String(format: table("daily_resets_at"), clock)
            // UI/UX Bureau (#1279 7224449908, 7226261490): the two-sentence confirmation is body text, not a
            // one-line button label, so it goes in the subtitle above the reset time. The button keeps
            // "Ask for more time": a repeat tap is collapsed on the server by `child_time_request:shield`.
            let subtitle: String
            switch situation {
            case .dailyLimitRequestSent:
                subtitle = table("daily_request_sent") + "\n" + resetLine
            default:
                subtitle = resetLine
            }
            return ShieldText(title: table("daily_title_time_up"),
                              subtitle: subtitle,
                              primaryButton: table("daily_ask_more_time"),
                              secondaryButton: table("block_exit_home"))
        }
    }

    /// A Latin-digit `HH:mm` for `date` on `timeZone`'s clock.
    ///
    /// Built from calendar components rather than `DateFormatter`, because a formatter follows the phone's locale
    /// and an Arabic device would render «١٢:٣٠». `String(format:)` with no locale argument never localises digits.
    public static func clockTime(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The text for an app shielded right now, from the rules the last sync stored in the app group. The clock is
    /// the phone's own: DeviceActivity starts and ends each interval on the device's local time, so that is the
    /// clock the shield is actually held by.
    public static func current(bundleIdentifier: String?, now: Date = Date(), timeZone: TimeZone = .current,
                               language: String = resolvedLanguage(),
                               dailyLimitResetsAt: Date? = nil,
                               requestSentResetsAt: Date? = nil) -> ShieldText {
        let situation = resolve(bundleIdentifier: bundleIdentifier, now: now, timeZone: timeZone,
                                dailyLimitResetsAt: dailyLimitResetsAt,
                                requestSentResetsAt: requestSentResetsAt)
        return make(situation: situation, language: language, timeZone: timeZone)
    }

    /// U105, Codex's first finding: **one** resolved cause, used by both the copy and the tap.
    ///
    /// The two used to be decided separately — `current()` looked at the window first, while the delegate asked
    /// only whether the daily limit was spent — so a phone with Bedtime overlapping an exhausted limit could show
    /// "Blocked by Bedtime" and still send a time request. Resolving once makes that divergence impossible rather
    /// than making two call sites agree.
    ///
    /// Order is the same as `activeWindow`'s: a window wins, because that is what the screen names. The daily limit
    /// only speaks when nothing else explains the shield.
    public static func resolve(bundleIdentifier: String?, now: Date = Date(), timeZone: TimeZone = .current,
                               dailyLimitResetsAt: Date? = nil,
                               requestSentResetsAt: Date? = nil) -> Situation {
        let window = activeWindow(bundleIdentifier: bundleIdentifier, now: now, timeZone: timeZone,
                                  bedtimeStart: RuleStore.bedtimeStart(), bedtimeEnd: RuleStore.bedtimeEnd(),
                                  routines: RuleStore.routineSchedules(), blocked: RuleStore.blockedApps(),
                                  alwaysAllowed: RuleStore.alwaysAllowedApps(), allowed: RuleStore.allowedApps())
        let explicitlyBlocked = bundleIdentifier.map { RuleStore.blockedApps().contains($0) } ?? false
        return resolve(window: window, dailyLimitResetsAt: dailyLimitResetsAt, requestSentResetsAt: requestSentResetsAt,
                       explicitlyBlocked: explicitlyBlocked)
    }

    /// The same ordering, with the window supplied instead of read from the rules, so the precedence is testable
    /// without an app group.
    ///
    /// An app the parent blocked outright keeps its plain blocked screen even when the day's limit is also spent:
    /// `activeWindow` returns nil for it, and minutes granted on a time request could never lift that block.
    public static func resolve(window: Window?, dailyLimitResetsAt: Date?,
                               requestSentResetsAt: Date? = nil, explicitlyBlocked: Bool = false) -> Situation {
        if let window { return .window(window) }
        if explicitlyBlocked { return .window(nil) }
        guard let resetsAt = dailyLimitResetsAt else { return .window(nil) }
        // U105, Codex's second finding: a request recorded for *this* reset means the confirmation is the truth.
        if let sent = requestSentResetsAt, abs(sent.timeIntervalSince(resetsAt)) < 1 {
            return .dailyLimitRequestSent(resetsAt: resetsAt)
        }
        return .dailyLimit(resetsAt: resetsAt)
    }

    /// Whether a resolved situation should send an **access** request rather than a time request. The tap follows
    /// the cause the screen shows: a window means "ask for access", the daily limit means "ask for more time".
    public static func sendsAccessRequest(_ situation: Situation) -> Bool {
        switch situation {
        case .window(let window): return window != nil
        case .dailyLimit, .dailyLimitRequestSent: return false
        }
    }

    /// The phone's language among the ones the block screen ships.
    ///
    /// #732: read afresh on every call. The shield extension is a long-lived process, and `Locale.preferredLanguages`
    /// there kept the language from before a system language change until a reboot (iPhone 13, 13 Nov), so the
    /// list comes from `freshPreferredLanguages`, which re-reads the system's preferences first.
    public static func preferredLanguage(preferences: () -> [String] = freshPreferredLanguages) -> String {
        Bundle.preferredLocalizations(from: SharedLanguage.supportedLanguages, forPreferences: preferences()).first ?? "en"
    }

    /// #732, second attempt: the language the shield uses. On a real iPhone the extension's own view of the language
    /// (`Locale.preferredLanguages`, `AppleLanguages`, its bundle's localization) stayed at the pre-switch language
    /// until the app was reinstalled, even in a fresh extension process. The main app is restarted by iOS on a
    /// language change and records the language it runs in to the app group (`SharedLanguage`), so that comes first;
    /// the extension's own read is the fallback for a phone whose app has not run since pairing.
    public static func resolvedLanguage(stored: String? = SharedLanguage.stored(),
                                        fallback: () -> String = { preferredLanguage() }) -> String {
        if let stored, SharedLanguage.supportedLanguages.contains(stored) { return stored }
        return fallback()
    }

    /// The phone's language list as it is now: the global `AppleLanguages` after re-reading the preferences, and
    /// `Locale.preferredLanguages` only when that cannot be read.
    public static func freshPreferredLanguages() -> [String] {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let value = CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication)
        if let languages = value as? [String], !languages.isEmpty { return languages }
        return Locale.preferredLanguages
    }

    // MARK: - Helpers

    private static func minutes(_ hhmm: String) -> Int? {
        parseHHMM(hhmm).map { $0.hour * 60 + $0.minute }
    }

    /// The weekday the window running at `now` started on, or nil when no window is running. Equal start and end
    /// is an empty window, as in the agent.
    static func startDay(now: Int, start: Int, end: Int, today: Int, yesterday: Int) -> Int? {
        if start == end { return nil }
        if start < end { return (start..<end).contains(now) ? today : nil }
        if now >= start { return today }
        if now < end { return yesterday }
        return nil
    }

    /// A lookup into the package's `Localizable.strings` for `language`, English when that table is missing.
    private static func strings(for language: String) -> (String) -> String {
        let bundle = Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
            ?? Bundle.module.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
            ?? Bundle.module
        return { key in bundle.localizedString(forKey: key, value: nil, table: nil) }
    }
}
