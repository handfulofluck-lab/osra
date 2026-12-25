import XCTest
@testable import FamilyShieldAgent

/// #511: the iPhone block screen names the window holding the app and when it ends, in English and Arabic, with
/// the wording Karim approved for Android (#502: Q10 window line; Q12 title and buttons).
final class ShieldTextTests: XCTestCase {

    private let fsi = "\u{2068}"
    private let pdi = "\u{2069}"
    private let qatar = TimeZone(identifier: "Asia/Qatar")!
    private let utc = TimeZone(identifier: "UTC")!

    /// Monday 2 Nov 2026 at `hh:mm` in `zone`.
    private func monday(_ hh: Int, _ mm: Int, in zone: TimeZone) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: hh, minute: mm))!
    }

    private let homework = RuleStore.RoutineSchedule(
        name: "Homework", startTime: "17:00", endTime: "19:00",
        swiftWeekdays: [2], // Monday in Foundation numbering
        blockedApps: ["com.example.game"], allowedApps: [])

    private func window(_ app: String?, at now: Date, zone: TimeZone, routines: [RuleStore.RoutineSchedule] = [],
                        blocked: [String] = [], allowed: [String] = []) -> ShieldText.Window? {
        ShieldText.activeWindow(bundleIdentifier: app, now: now, timeZone: zone,
                                bedtimeStart: "21:00", bedtimeEnd: "07:00", routines: routines,
                                blocked: blocked, alwaysAllowed: [], allowed: allowed)
    }

    // MARK: - Which window

    func testBedtimeAndARoutineEachNameTheirWindowAndEnd() {
        XCTAssertEqual(window("com.example.game", at: monday(22, 0, in: utc), zone: utc), .bedtime(endsAt: "07:00"))
        XCTAssertEqual(window("com.example.game", at: monday(17, 30, in: utc), zone: utc, routines: [homework]),
                       .routine(name: "Homework", endsAt: "19:00"))
        XCTAssertNil(window("com.example.game", at: monday(19, 0, in: utc), zone: utc, routines: [homework]),
                     "the end of a window is outside it")
    }

    func testAPlainBlockAndAnAllowedAppNameNothing() {
        // Explicitly blocked: the rule itself, not a window, even inside bedtime.
        XCTAssertNil(window("com.example.game", at: monday(22, 0, in: utc), zone: utc, blocked: ["com.example.game"]))
        // Allowed by the parent: bedtime does not hold it.
        XCTAssertNil(window("com.example.reader", at: monday(22, 0, in: utc), zone: utc, allowed: ["com.example.reader"]))
        // The dialer is essential.
        XCTAssertNil(window("com.apple.mobilephone", at: monday(22, 0, in: utc), zone: utc))
        // A website shield is the web filter.
        XCTAssertNil(window(nil, at: monday(22, 0, in: utc), zone: utc))
        // Outside every window.
        XCTAssertNil(window("com.example.game", at: monday(12, 0, in: utc), zone: utc))
    }

    func testAnOvernightBedtimeIsReadOnTheGivenZoneNotThePhones() {
        // 20:00 UTC is 23:00 in Doha: inside a 21:00–07:00 bedtime there, outside it in UTC.
        let instant = monday(20, 0, in: utc)
        XCTAssertEqual(window("com.example.game", at: instant, zone: qatar), .bedtime(endsAt: "07:00"))
        XCTAssertNil(window("com.example.game", at: instant, zone: utc))
        // And after midnight it still ends the next morning.
        XCTAssertEqual(window("com.example.game", at: monday(3, 0, in: qatar), zone: qatar), .bedtime(endsAt: "07:00"))
    }

    func testAnOvernightRoutineCountsTheDayItStarted() {
        let late = RuleStore.RoutineSchedule(name: "Late", startTime: "22:00", endTime: "02:00",
                                             swiftWeekdays: [1], // Sunday
                                             blockedApps: ["com.example.game"], allowedApps: [])
        // Monday 01:00 is inside Sunday's 22:00–02:00 routine.
        XCTAssertEqual(window("com.example.game", at: monday(1, 0, in: utc), zone: utc, routines: [late]),
                       .routine(name: "Late", endsAt: "02:00"))
    }

    func testAnAllowListRoutineHoldsEverythingButItsApps() {
        let reading = RuleStore.RoutineSchedule(name: "Reading", startTime: "17:00", endTime: "19:00",
                                                swiftWeekdays: [2], // Monday
                                                blockedApps: [], allowedApps: ["com.example.reader"])
        // An app outside the routine's list is held by the routine.
        XCTAssertEqual(window("com.example.game", at: monday(17, 30, in: utc), zone: utc, routines: [reading]),
                       .routine(name: "Reading", endsAt: "19:00"))
        // The routine's own app is not held by it, and nothing else holds it at 17:30.
        XCTAssertNil(window("com.example.reader", at: monday(17, 30, in: utc), zone: utc, routines: [reading]))
    }

    func testARoutineInsideBedtimeIsNamedRatherThanBedtime() {
        let late = RuleStore.RoutineSchedule(name: "Homework", startTime: "21:30", endTime: "22:30",
                                             swiftWeekdays: [2], // Monday
                                             blockedApps: ["com.example.game"], allowedApps: [])
        XCTAssertEqual(window("com.example.game", at: monday(22, 0, in: utc), zone: utc, routines: [late]),
                       .routine(name: "Homework", endsAt: "22:30"))
    }

    // MARK: - What it says

    func testTheWindowLineInEnglishAndArabic() {
        XCTAssertEqual(ShieldText.make(window: .bedtime(endsAt: "07:00"), language: "en").subtitle,
                       "Blocked by \(fsi)Bedtime\(pdi) until \(fsi)07:00\(pdi)")
        XCTAssertEqual(ShieldText.make(window: .bedtime(endsAt: "07:00"), language: "ar").subtitle,
                       "محجوب بواسطة \(fsi)وقت النوم\(pdi) حتى \(fsi)07:00\(pdi)")
        XCTAssertEqual(ShieldText.make(window: .routine(name: "Homework", endsAt: "19:00"), language: "en").subtitle,
                       "Blocked by \(fsi)Homework\(pdi) until \(fsi)19:00\(pdi)")
    }

    func testNoWindowAndABlankRoutineNameShowNoLine() {
        XCTAssertNil(ShieldText.make(window: nil, language: "ar").subtitle)
        XCTAssertNil(ShieldText.make(window: .routine(name: "  ", endsAt: "19:00"), language: "en").subtitle)
    }

    func testTheArabicEqualsKarimsApprovedWordingLiterally() {
        // Pinned verbatim (the #486 / #491 / #502 pattern): a paraphrase is a change Karim did not approve.
        let ar = ShieldText.make(window: .bedtime(endsAt: "07:00"), language: "ar")
        XCTAssertEqual(ar.title, "حجب والدك أو والدتك هذا التطبيق")
        XCTAssertEqual(ar.primaryButton, "اطلب السماح")
        XCTAssertEqual(ar.secondaryButton, "إغلاق التطبيق", "U10, the Bureau's line of 13 Nov")
        let en = ShieldText.make(window: nil, language: "en")
        XCTAssertEqual(en.title, "This app is blocked by your parent")
        XCTAssertEqual(en.primaryButton, "Request access")
        XCTAssertEqual(en.secondaryButton, "Close app", "U10: fits one line on the smallest iPhone")
    }

    func testAnEnglishRoutineNameInTheArabicLineKeepsBothPlaceholdersInOrder() {
        let line = ShieldText.make(window: .routine(name: "Homework", endsAt: "19:00"), language: "ar").subtitle
        XCTAssertEqual(line, "محجوب بواسطة \(fsi)Homework\(pdi) حتى \(fsi)19:00\(pdi)")
        let name = try? XCTUnwrap(line?.range(of: "Homework"))
        let time = try? XCTUnwrap(line?.range(of: "19:00"))
        XCTAssertNotNil(name)
        XCTAssertNotNil(time)
        if let name, let time { XCTAssertLessThan(name.lowerBound, time.lowerBound, "the window, then the time") }
    }

    func testAnUnshippedLanguageFallsBackToEnglish() {
        XCTAssertEqual(ShieldText.make(window: nil, language: "de").title, "This app is blocked by your parent")
    }

    /// #732: the language is resolved on every call, so a system language change reaches the next shield in the
    /// same extension process, with no cached `Locale` or `Bundle`.
    func testTheLanguageIsResolvedAgainOnEveryCall() {
        var system = ["en-US"]
        XCTAssertEqual(ShieldText.preferredLanguage(preferences: { system }), "en")
        system = ["ar-AE", "en-US"]
        XCTAssertEqual(ShieldText.preferredLanguage(preferences: { system }), "ar", "the same process, after the change")
        XCTAssertEqual(ShieldText.make(window: nil, language: ShieldText.preferredLanguage(preferences: { system })).title,
                       ShieldText.make(window: nil, language: "ar").title)
        system = ["de-DE"]
        XCTAssertEqual(ShieldText.preferredLanguage(preferences: { system }), "en", "an unshipped language falls back")
    }

    func testTheShieldReadsTheLanguageFreshly() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        let text = try String(contentsOf: folder.appendingPathComponent("ShieldText.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("preferences: () -> [String] = freshPreferredLanguages"), "the default re-reads")
        XCTAssertTrue(text.contains("CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)"))
        XCTAssertTrue(text.contains("language: String = resolvedLanguage()"), "current() resolves per call")
        XCTAssertTrue(text.contains("fallback: () -> String = { preferredLanguage() }"), "the fresh read is the fallback")
        XCTAssertFalse(text.contains("static let language"), "no cached language")
        XCTAssertFalse(text.contains("forPreferences: Locale.preferredLanguages"), "not the cached list")
    }

    // MARK: - #732: the app group's language comes first

    func testTheRecordedLanguageWinsOverTheExtensionsOwnRead() {
        XCTAssertEqual(ShieldText.resolvedLanguage(stored: "ar", fallback: { "en" }), "ar",
                       "the app ran in Arabic after the switch; the extension still reads English")
        XCTAssertEqual(ShieldText.resolvedLanguage(stored: "en", fallback: { "ar" }), "en", "and back")
        XCTAssertEqual(ShieldText.resolvedLanguage(stored: nil, fallback: { "ar" }), "ar", "nothing recorded yet")
        XCTAssertEqual(ShieldText.resolvedLanguage(stored: "de", fallback: { "en" }), "en", "an unshipped value is ignored")
    }

    func testTheAppRecordsTheLanguageItRunsIn() {
        let name = "ShieldTextTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        SharedLanguage.record(["ar-AE", "en-AE"], defaults: defaults)
        XCTAssertEqual(SharedLanguage.stored(defaults: defaults), "ar")
        SharedLanguage.record(["en-US"], defaults: defaults)
        XCTAssertEqual(SharedLanguage.stored(defaults: defaults), "en")
        SharedLanguage.record(["de-DE"], defaults: defaults)
        XCTAssertEqual(SharedLanguage.stored(defaults: defaults), "en", "an unshipped language records English")
    }

    func testTheAppRecordsAtLaunchAndOnALocaleChange() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("App/OSRAAgentApp.swift"), encoding: .utf8)
        XCTAssertTrue(app.contains("SharedLanguage.record()"), "at launch")
        XCTAssertTrue(app.contains("NSLocale.currentLocaleDidChangeNotification"), "and when the locale changes")
        let text = try String(contentsOf: root.appendingPathComponent("Sources/FamilyShieldAgent/ShieldText.swift"),
                              encoding: .utf8)
        XCTAssertTrue(text.contains("language: String = resolvedLanguage()"), "the shield reads the recorded language first")
    }

    // MARK: - U105: the daily-limit shield

    /// U105: the limit is its own shield, with the approved title, reset line and button, and "Close app" kept.
    func testDailyLimitNamesTheResetTimeAndOffersMoreTime() {
        let text = ShieldText.make(situation: .dailyLimit(resetsAt: monday(0, 0, in: utc)),
                                   language: "en", timeZone: utc)
        XCTAssertEqual(text.title, "Daily time is up")
        XCTAssertEqual(text.subtitle, "Your time resets at \(fsi)00:00\(pdi)")
        XCTAssertEqual(text.primaryButton, "Ask for more time")
        XCTAssertEqual(text.secondaryButton, "Close app")
    }

    /// U105, the blocking rule for Arabic: the reset time stays Latin-digit `HH:mm` and is isolated with FSI/PDI.
    /// A `DateFormatter` with the phone's locale would render «١٢:٣٠» here, so this asserts on the scalars.
    func testArabicDailyLimitKeepsLatinDigitsAndIsolatesTheTime() {
        let text = ShieldText.make(situation: .dailyLimit(resetsAt: monday(0, 0, in: utc)),
                                   language: "ar", timeZone: utc)
        XCTAssertEqual(text.title, "انتهى الوقت المحدد لليوم")
        let subtitle = text.subtitle ?? ""
        XCTAssertTrue(subtitle.contains("\(fsi)00:00\(pdi)"),
                      "the reset time must be Latin digits inside FSI/PDI: \(subtitle)")
        let arabicIndic = subtitle.unicodeScalars.filter { (0x0660...0x0669).contains($0.value) }
        XCTAssertTrue(arabicIndic.isEmpty, "Arabic-Indic digits leaked into the Arabic reset line: \(subtitle)")
        XCTAssertEqual(text.primaryButton, "اطلب وقتًا إضافيًا")
        XCTAssertEqual(text.secondaryButton, "إغلاق التطبيق")
    }

    /// U105 + UI/UX Bureau (#1279 7226261490): after the child asks, the confirmation sentence goes in the
    /// subtitle above the reset line, and no button carries it. The primary stays "Ask for more time".
    func testTheRequestSentShieldSaysTheParentWasAskedInTheSubtitleNotAButton() {
        let en = ShieldText.make(situation: .dailyLimitRequestSent(resetsAt: monday(0, 0, in: utc)),
                                 language: "en", timeZone: utc)
        let enSent = "Asked your parent. You'll get more time if they say yes."
        XCTAssertEqual(en.title, "Daily time is up")
        XCTAssertEqual(en.subtitle, enSent + "\n" + "Your time resets at \(fsi)00:00\(pdi)")
        XCTAssertEqual(en.primaryButton, "Ask for more time")
        XCTAssertEqual(en.secondaryButton, "Close app")
        XCTAssertFalse(en.primaryButton.contains(enSent), "the confirmation must not be a button label")
        XCTAssertFalse(en.secondaryButton.contains(enSent), "the confirmation must not be a button label")

        let ar = ShieldText.make(situation: .dailyLimitRequestSent(resetsAt: monday(0, 0, in: utc)),
                                 language: "ar", timeZone: utc)
        let arSent = "أُرسل طلبك إلى أهلك. ستحصل على وقت إضافي إذا وافقوا."
        XCTAssertEqual(ar.subtitle, arSent + "\n" + "يتجدّد وقتك الساعة \(fsi)00:00\(pdi)")
        XCTAssertEqual(ar.primaryButton, "اطلب وقتًا إضافيًا")
        XCTAssertFalse(ar.primaryButton.contains(arSent), "the confirmation must not be a button label")

        // The plain daily-limit shield is unchanged: reset line only, same buttons.
        let before = ShieldText.make(situation: .dailyLimit(resetsAt: monday(0, 0, in: utc)),
                                     language: "en", timeZone: utc)
        XCTAssertEqual(before.subtitle, "Your time resets at \(fsi)00:00\(pdi)")
        XCTAssertEqual(before.primaryButton, "Ask for more time")
    }

    /// U105: the clock is built from calendar components, so it is Latin `HH:mm` on any zone and never localised.
    func testTheResetClockIsLatinDigitsOnAnyZone() {
        XCTAssertEqual(ShieldText.clockTime(monday(0, 0, in: utc), timeZone: utc), "00:00")
        XCTAssertEqual(ShieldText.clockTime(monday(0, 0, in: utc), timeZone: qatar), "03:00")
        XCTAssertEqual(ShieldText.clockTime(monday(9, 5, in: qatar), timeZone: qatar), "09:05")
        for value in ["00:00", "03:00", "09:05"] {
            XCTAssertTrue(value.unicodeScalars.allSatisfy { $0.isASCII }, "not Latin digits: \(value)")
        }
    }

    // MARK: - U105, Codex's two runtime findings

    private func setBedtime(_ start: String, _ end: String) {
        let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)
        defaults?.set(start, forKey: "rules.bedtimeStart")
        defaults?.set(end, forKey: "rules.bedtimeEnd")
    }

    private func clearBedtime() {
        let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)
        defaults?.removeObject(forKey: "rules.bedtimeStart")
        defaults?.removeObject(forKey: "rules.bedtimeEnd")
    }

    /// Codex's first finding: Bedtime overlapping an exhausted daily limit. The screen says Bedtime, so the tap
    /// must send the **access** request — never a time request. One resolver decides both, so they cannot diverge.
    func testBedtimeOverExhaustedLimitNamesTheWindowAndSendsTheAccessRequest() {
        setBedtime("21:00", "07:00")
        defer { clearBedtime() }
        let resets = monday(0, 0, in: utc)
        // 23:00 is inside 21:00–07:00, with the limit spent as well: both conditions true.
        let situation = ShieldText.resolve(bundleIdentifier: "com.example.game",
                                           now: monday(23, 0, in: utc), timeZone: utc,
                                           dailyLimitResetsAt: resets)
        XCTAssertEqual(situation, .window(.bedtime(endsAt: "07:00")),
                       "the window is what the screen names when both are true")
        XCTAssertTrue(ShieldText.sendsAccessRequest(situation),
                      "a Bedtime shield must ask for access, not for more time")
        let text = ShieldText.make(situation: situation, language: "en", timeZone: utc)
        XCTAssertEqual(text.title, "This app is blocked by your parent")
        XCTAssertEqual(text.primaryButton, "Request access")
        XCTAssertTrue(text.subtitle?.contains("Bedtime") == true)
    }

    /// Codex's second finding: an accepted ask for **this** reset makes the next configuration the confirmation.
    /// This goes through the resolver, not by building `.dailyLimitRequestSent` directly.
    func testAnAcceptedRequestForThisResetReachesTheConfirmationThroughTheResolver() {
        let resets = monday(0, 0, in: utc)
        DailyLimitRequestStore.record(resetsAt: resets)
        defer { DailyLimitRequestStore.clear() }
        let sent = DailyLimitRequestStore.recordedResetsAt(matching: resets)
        XCTAssertNotNil(sent, "the record belongs to this reset")
        let situation = ShieldText.resolve(bundleIdentifier: nil, now: monday(12, 0, in: utc), timeZone: utc,
                                           dailyLimitResetsAt: resets, requestSentResetsAt: sent)
        XCTAssertEqual(situation, .dailyLimitRequestSent(resetsAt: resets))
        XCTAssertFalse(ShieldText.sendsAccessRequest(situation))
        let text = ShieldText.make(situation: situation, language: "en", timeZone: utc)
        XCTAssertTrue(text.subtitle?.contains("Asked your parent") == true,
                      "the confirmation is body text above the reset line")
        XCTAssertEqual(text.primaryButton, "Ask for more time")
    }

    /// Yesterday's record must not show today's confirmation.
    func testAStaleRequestRecordDoesNotReachTheConfirmation() {
        let yesterday = monday(0, 0, in: utc)
        let today = yesterday.addingTimeInterval(24 * 60 * 60)
        DailyLimitRequestStore.record(resetsAt: yesterday)
        defer { DailyLimitRequestStore.clear() }
        let sent = DailyLimitRequestStore.recordedResetsAt(matching: today)
        XCTAssertNil(sent, "yesterday's ask does not belong to today's reset")
        let situation = ShieldText.resolve(bundleIdentifier: nil, now: monday(12, 0, in: utc), timeZone: utc,
                                           dailyLimitResetsAt: today, requestSentResetsAt: sent)
        XCTAssertEqual(situation, .dailyLimit(resetsAt: today))
    }

    // MARK: - #1148: multi-locale shield coverage

    /// #1148: every ShieldText key resolves in every shipped language with FSI/PDI isolation and Western digits
    /// (including Urdu RTL, which must never leak Arabic-Indic or Extended Arabic-Indic digits).
    /// Mutant: drop `block_window_line` or `daily_resets_at` from `ur.lproj` or `tr.lproj` -> this test fails.
    func testEveryShieldKeyResolvesAcrossAllSupportedLanguagesWithIsolationAndWesternDigits() {
        let resets = monday(0, 0, in: utc)
        let enBedtime = ShieldText.make(window: .bedtime(endsAt: "07:00"), language: "en")
        let enDaily = ShieldText.make(situation: .dailyLimit(resetsAt: resets), language: "en", timeZone: utc)

        for lang in SharedLanguage.supportedLanguages {
            let bedtime = ShieldText.make(window: .bedtime(endsAt: "07:00"), language: lang)
            XCTAssertFalse(bedtime.title.isEmpty, "\(lang) empty title")
            XCTAssertNotEqual(bedtime.title, "block_title_blocked", "\(lang) raw key title")
            XCTAssertNotEqual(bedtime.primaryButton, "block_request_access", "\(lang) raw key primaryButton")
            XCTAssertNotEqual(bedtime.secondaryButton, "block_exit_home", "\(lang) raw key secondaryButton")
            let bedtimeSub = bedtime.subtitle ?? ""
            XCTAssertTrue(bedtimeSub.contains("\(fsi)07:00\(pdi)"), "\(lang) bedtime subtitle missing isolated time: \(bedtimeSub)")

            let routine = ShieldText.make(window: .routine(name: "Homework", endsAt: "19:00"), language: lang)
            let routineSub = routine.subtitle ?? ""
            XCTAssertTrue(routineSub.contains("\(fsi)Homework\(pdi)"), "\(lang) routine subtitle missing isolated name: \(routineSub)")
            XCTAssertTrue(routineSub.contains("\(fsi)19:00\(pdi)"), "\(lang) routine subtitle missing isolated time: \(routineSub)")

            let daily = ShieldText.make(situation: .dailyLimit(resetsAt: resets), language: lang, timeZone: utc)
            let sent = ShieldText.make(situation: .dailyLimitRequestSent(resetsAt: resets), language: lang, timeZone: utc)
            let dailySub = daily.subtitle ?? ""
            let sentSub = sent.subtitle ?? ""
            XCTAssertTrue(dailySub.contains("\(fsi)00:00\(pdi)"), "\(lang) daily subtitle missing isolated reset clock: \(dailySub)")
            XCTAssertTrue(sentSub.contains("\(fsi)00:00\(pdi)"), "\(lang) sent subtitle missing isolated reset clock: \(sentSub)")
            XCTAssertNotEqual(sentSub, dailySub, "\(lang) request-sent subtitle must include confirmation line")
            for line in [bedtimeSub, routineSub, dailySub, sentSub] {
                let nonWesternDigits = line.unicodeScalars.filter {
                    (0x0660...0x0669).contains($0.value) || (0x06F0...0x06F9).contains($0.value)
                }
                XCTAssertTrue(nonWesternDigits.isEmpty, "\(lang) non-Western digits leaked into shield line: \(line)")
            }

            if lang != "en" {
                XCTAssertNotEqual(bedtime.title, enBedtime.title, "\(lang) title fell back to English")
                XCTAssertNotEqual(bedtime.primaryButton, enBedtime.primaryButton, "\(lang) primary button fell back to English")
                XCTAssertNotEqual(bedtime.secondaryButton, enBedtime.secondaryButton, "\(lang) secondary button fell back to English")
                XCTAssertNotEqual(daily.title, enDaily.title, "\(lang) daily-limit title fell back to English")
            }
        }
    }

    /// #1148: `SharedLanguage` and `ShieldText` accept every shipped language and fall back to English for unshipped ones.
    /// Mutant: revert `SharedLanguage.supportedLanguages` to `["en", "ar"]` -> `tr`/`ur`/`id`/`ms` assertions fail.
    func testSharedLanguageAndShieldResolveEverySupportedLocale() {
        let cases: [(preference: String, expected: String)] = [
            ("en-US", "en"),
            ("ar-AE", "ar"),
            ("tr-TR", "tr"),
            ("ur-PK", "ur"),
            ("id-ID", "id"),
            ("ms-MY", "ms"),
            ("fr-FR", "fr"),
            ("de-DE", "en"),
        ]
        let suite = "ShieldTextTests.multi.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        for entry in cases {
            XCTAssertEqual(SharedLanguage.language(for: [entry.preference]), entry.expected,
                           "SharedLanguage.language mismatch for \(entry.preference)")
            XCTAssertEqual(ShieldText.preferredLanguage(preferences: { [entry.preference] }), entry.expected,
                           "ShieldText.preferredLanguage mismatch for \(entry.preference)")
            SharedLanguage.record([entry.preference], defaults: defaults)
            XCTAssertEqual(SharedLanguage.stored(defaults: defaults), entry.expected,
                           "SharedLanguage.record mismatch for \(entry.preference)")
            XCTAssertEqual(ShieldText.resolvedLanguage(stored: entry.expected, fallback: { "en" }), entry.expected,
                           "ShieldText.resolvedLanguage mismatch for \(entry.expected)")
        }
        XCTAssertEqual(ShieldText.resolvedLanguage(stored: "de", fallback: { "tr" }), "tr",
                       "unshipped stored value falls back to extension read")
    }
}
