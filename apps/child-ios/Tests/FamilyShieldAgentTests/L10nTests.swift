import XCTest
@testable import FamilyShieldAgent

/// 5.5, Arabic Language Bureau: OSRA Kids' own screens read from the package's tables. Every key exists in English
/// and Arabic, every key the code asks for exists, and the Arabic plural and formatted lines come out as the Bureau
/// wrote them (Karim approved the set on 12 Nov, 11:20Z).
final class L10nTests: XCTestCase {

    private func table(_ language: String) throws -> [String: String] {
        let path = try XCTUnwrap(Bundle.module.path(forResource: "Localizable", ofType: "strings",
                                                    inDirectory: nil, forLocalization: language),
                                 "no \(language) Localizable.strings in the package bundle")
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
    }

    func testEnglishAndArabicHaveTheSameKeysAndNoEmptyLine() throws {
        let en = try table("en"), ar = try table("ar")
        XCTAssertEqual(Set(en.keys), Set(ar.keys), "a key in one language only")
        XCTAssertTrue(ar.values.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        XCTAssertGreaterThanOrEqual(en.count, 80)
    }

    func testEveryKeyTheCodeAsksForExists() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/FamilyShieldAgent")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        let pattern = try NSRegularExpression(pattern: #"L10n\.tr\("([a-z_]+)""#)
        var used = Set<String>()
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                used.insert(String(text[Range(m.range(at: 1), in: text)!]))
            }
        }
        XCTAssertGreaterThanOrEqual(used.count, 70, "the views read their text through L10n")
        let en = try table("en"), ar = try table("ar")
        let plurals: Set<String> = ["pin_wrong", "pin_locked"]
        for key in used.subtracting(plurals) {
            XCTAssertNotNil(en[key], "en has no \(key)")
            XCTAssertNotNil(ar[key], "ar has no \(key)")
        }
    }

    func testTheArabicPluralsFollowTheBureauForms() {
        XCTAssertEqual(L10n.tr("pin_wrong", language: "ar", 1), "رمز PIN غير صحيح. بقيت محاولة واحدة قبل الإيقاف المؤقت.")
        XCTAssertEqual(L10n.tr("pin_wrong", language: "ar", 2), "رمز PIN غير صحيح. بقيت محاولتان قبل الإيقاف المؤقت.")
        XCTAssertEqual(L10n.tr("pin_wrong", language: "ar", 3), "رمز PIN غير صحيح. بقيت 3 محاولات قبل الإيقاف المؤقت.")
        XCTAssertEqual(L10n.tr("pin_locked", language: "ar", 1), "محاولات خاطئة كثيرة. حاول مرة أخرى بعد ثانية واحدة.")
        XCTAssertEqual(L10n.tr("pin_locked", language: "ar", 2), "محاولات خاطئة كثيرة. حاول مرة أخرى بعد ثانيتين.")
        XCTAssertEqual(L10n.tr("pin_locked", language: "ar", 5), "محاولات خاطئة كثيرة. حاول مرة أخرى بعد 5 ثوانٍ.")
        XCTAssertEqual(L10n.tr("pin_locked", language: "ar", 30), "محاولات خاطئة كثيرة. حاول مرة أخرى بعد 30 ثانية.")
        XCTAssertEqual(L10n.tr("pin_wrong", language: "en", 1), "Wrong PIN. 1 try left before a pause.")
        XCTAssertEqual(L10n.tr("pin_wrong", language: "en", 4), "Wrong PIN. 4 tries left before a pause.")
    }

    func testFormattedAndChangedLines() {
        XCTAssertEqual(L10n.tr("groups_counts", language: "ar", 5, 1, 2), "التطبيقات: 5 · الفئات: 1 · المواقع: 2")
        XCTAssertEqual(L10n.tr("pair_error_http", language: "ar", 403), "رفض الخادم الطلب (HTTP 403).")
        // An Arabic format isolates each %@ argument (U+2068 … U+2069), as the block screen expects (ShieldTextTests).
        XCTAssertEqual(L10n.tr("block_window_line", language: "ar", "Bedtime", "07:00"),
                       "محجوب بواسطة \u{2068}Bedtime\u{2069} حتى \u{2068}07:00\u{2069}")
        XCTAssertEqual(L10n.tr("pair_section_title", language: "en"), "OSRA Kids", "not OSRA Child Agent")
        XCTAssertFalse(L10n.tr("pair_error_save", language: "en").contains("app group"), "no developer sentence for a family")
    }
}


extension L10nTests {
    func testRingEnglishStringsFollowTheBureau() {
        XCTAssertEqual(L10n.tr("ring_title", language: "en"), "Your parent is ringing this phone")
        XCTAssertEqual(L10n.tr("ring_alarm_title", language: "en"), "Your parent is ringing this phone")
        XCTAssertEqual(L10n.tr("ring_explanation", language: "en"),
                       "Your parent is trying to find this phone or reach you. The ring stops when your parent stops it from their app or enters the parent PIN here. It stops by itself after 5 minutes.")
        XCTAssertEqual(L10n.tr("ring_notification_body", language: "en"),
                       "Open OSRA Kids so your parent can enter the parent PIN.")
        XCTAssertEqual(L10n.tr("ring_dismiss", language: "en"), "Open OSRA Kids")
        XCTAssertEqual(L10n.tr("ring_alert_ok", language: "en"), "OK")
    }

    func testRingArabicStringsFollowTheBureau() {
        XCTAssertEqual(L10n.tr("ring_title", language: "ar"), "هذا الهاتف يرنّ بطلب من والدك أو والدتك")
        XCTAssertEqual(L10n.tr("ring_alarm_title", language: "ar"), "هذا الهاتف يرنّ بطلب من والدك أو والدتك")
        XCTAssertEqual(L10n.tr("ring_notification_title", language: "ar"), "هذا الهاتف يرنّ بطلب من والدك أو والدتك")
        XCTAssertEqual(L10n.tr("ring_explanation", language: "ar"),
                       "يحاول والدك أو والدتك العثور على هذا الهاتف أو التواصل معك. يتوقف الرنين عند إيقافه من تطبيق الوالدين، أو عند إدخال رمز PIN للوالدين هنا. ويتوقف تلقائيًا بعد 5 دقائق.")
        XCTAssertEqual(L10n.tr("ring_pin_title", language: "ar"), "رمز PIN للوالدين")
        XCTAssertEqual(L10n.tr("ring_notification_body", language: "ar"),
                       "افتح تطبيق أسرة للأطفال ليُدخل والدك أو والدتك رمز PIN للوالدين.")
        XCTAssertEqual(L10n.tr("ring_dismiss", language: "ar"), "فتح تطبيق أسرة للأطفال")
        XCTAssertEqual(L10n.tr("ring_alert_ok", language: "ar"), "حسنًا")
    }

    /// #857, Arabic Language Bureau: the Screen Time footers tell the child to tap the button by its name, so
    /// they quote it word for word («تشغيل», never «تفعيل»).
    func testScreenTimeFootersNameTheButtonExactly() throws {
        let ar = try table("ar")
        let button = try XCTUnwrap(ar["screen_time_button"])
        XCTAssertEqual(button, "تشغيل مدة استخدام الجهاز")
        for key in ["screen_time_footer_off", "screen_time_footer_denied"] {
            let footer = try XCTUnwrap(ar[key])
            XCTAssertTrue(footer.contains("«\(button)»"), "\(key) must name the button «\(button)»")
            XCTAssertFalse(footer.contains("تفعيل مدة استخدام الجهاز"), "\(key) still says «تفعيل»")
        }
    }

    func testAlarmPermissionIsLocalizedWithTheApprovedLines() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App")
        let en = try XCTUnwrap(NSDictionary(contentsOfFile: app.appendingPathComponent("en.lproj/InfoPlist.strings").path) as? [String: String])
        let ar = try XCTUnwrap(NSDictionary(contentsOfFile: app.appendingPathComponent("ar.lproj/InfoPlist.strings").path) as? [String: String])
        XCTAssertEqual(en["NSAlarmKitUsageDescription"],
                       "OSRA Kids rings this phone out loud when your parent rings it, even in Silent mode, in a Focus, or with the volume turned down.")
        XCTAssertEqual(ar["NSAlarmKitUsageDescription"],
                       "يُصدر تطبيق أسرة للأطفال رنينًا مسموعًا على هذا الهاتف عندما يطلب والدك أو والدتك ذلك، حتى في النمط الصامت، أو عند تشغيل تركيز، أو عند خفض مستوى الصوت.")
    }

    /// #760: if the notification service extension does not run, iOS falls back to the keys in the
    /// app's own bundle. Keep those two keys identical to the package's Bureau-approved strings.
    func testRingNotificationStringsAreAlsoInTheAppBundle() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App")
        let appEn = try XCTUnwrap(NSDictionary(contentsOfFile: app.appendingPathComponent("en.lproj/Localizable.strings").path) as? [String: String])
        let appAr = try XCTUnwrap(NSDictionary(contentsOfFile: app.appendingPathComponent("ar.lproj/Localizable.strings").path) as? [String: String])
        let packageEn = try table("en")
        let packageAr = try table("ar")
        for key in ["ring_notification_title", "ring_notification_body"] {
            XCTAssertEqual(appEn[key], packageEn[key], "en app bundle drift for \(key)")
            XCTAssertEqual(appAr[key], packageAr[key], "ar app bundle drift for \(key)")
        }
    }

    /// #760 device row: the notification service extension schedules AlarmKit in its own process, so iOS
    /// requires the usage description in the extension's Info.plist and localized InfoPlist.strings too.
    func testAlarmPermissionIsAlsoInTheRingServiceExtension() throws {
        let ext = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Extensions/RingService")
        let info = try XCTUnwrap(NSDictionary(contentsOfFile: ext.appendingPathComponent("Info.plist").path) as? [String: Any])
        XCTAssertEqual(info["NSAlarmKitUsageDescription"] as? String,
                       "OSRA Kids rings this phone out loud when your parent rings it, even in Silent mode, in a Focus, or with the volume turned down.")
        let en = try XCTUnwrap(NSDictionary(contentsOfFile: ext.appendingPathComponent("en.lproj/InfoPlist.strings").path) as? [String: String])
        let ar = try XCTUnwrap(NSDictionary(contentsOfFile: ext.appendingPathComponent("ar.lproj/InfoPlist.strings").path) as? [String: String])
        XCTAssertEqual(en["NSAlarmKitUsageDescription"],
                       "OSRA Kids rings this phone out loud when your parent rings it, even in Silent mode, in a Focus, or with the volume turned down.")
        XCTAssertEqual(ar["NSAlarmKitUsageDescription"],
                       "يُصدر تطبيق أسرة للأطفال رنينًا مسموعًا على هذا الهاتف عندما يطلب والدك أو والدتك ذلك، حتى في النمط الصامت، أو عند تشغيل تركيز، أو عند خفض مستوى الصوت.")
    }

    private func placeholders(in format: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"%(\d+\$)?[@d]"#)
        return regex.matches(in: format, range: NSRange(format.startIndex..., in: format))
            .compactMap { Range($0.range, in: format).map { String(format[$0]) } }
            .sorted()
    }

    /// #1148: every shipped language has 100% key, placeholder, plural, InfoPlist, and extension-bundle parity.
    /// Mutant: delete one key or corrupt one placeholder in `tr.lproj`, `ur.lproj`, `id.lproj`, or `ms.lproj`,
    /// or remove a locale from any extension's `Info.plist` -> this test fails.
    func testAllSupportedLanguagesHaveCompleteKeyPlaceholderAndPluralParity() throws {
        let en = try table("en")
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appDir = root.appendingPathComponent("App")
        let ringExtDir = root.appendingPathComponent("Extensions/RingService")
        let localizedTargets = [
            "App",
            "Extensions/Monitor",
            "Extensions/RingService",
            "Extensions/ShieldAction",
            "Extensions/ShieldConfiguration",
        ]

        for target in localizedTargets {
            let targetDir = root.appendingPathComponent(target)
            let info = try XCTUnwrap(NSDictionary(contentsOfFile: targetDir.appendingPathComponent("Info.plist").path) as? [String: Any],
                                     "missing Info.plist in \(target)")
            let declared = try XCTUnwrap(info["CFBundleLocalizations"] as? [String],
                                         "missing CFBundleLocalizations in \(target)")
            for lang in SharedLanguage.supportedLanguages {
                XCTAssertTrue(declared.contains(lang), "\(target)/Info.plist missing \(lang) in CFBundleLocalizations")
                XCTAssertTrue(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("\(lang).lproj/InfoPlist.strings").path),
                              "\(target) missing \(lang).lproj/InfoPlist.strings")
            }
        }

        for lang in SharedLanguage.supportedLanguages {
            let localized = try table(lang)
            XCTAssertEqual(Set(en.keys), Set(localized.keys), "key mismatch between en and \(lang)")
            for (key, enValue) in en {
                let value = try XCTUnwrap(localized[key], "\(lang) missing \(key)")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "\(lang) has blank value for \(key)")
                XCTAssertEqual(try placeholders(in: enValue), try placeholders(in: value),
                               "placeholder mismatch for \(key) in \(lang)")
            }

            for count in [1, 2, 3, 5] {
                let wrong = L10n.tr("pin_wrong", language: lang, count)
                XCTAssertNotEqual(wrong, "pin_wrong", "\(lang) pin_wrong fell back to raw key")
                XCTAssertFalse(wrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(wrong.contains("%#@"), "\(lang) pin_wrong leaked stringsdict format")
            }
            for seconds in [1, 2, 5, 30] {
                let locked = L10n.tr("pin_locked", language: lang, seconds)
                XCTAssertNotEqual(locked, "pin_locked", "\(lang) pin_locked fell back to raw key")
                XCTAssertFalse(locked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(locked.contains("%#@"), "\(lang) pin_locked leaked stringsdict format")
            }

            let appStrings = try XCTUnwrap(
                NSDictionary(contentsOfFile: appDir.appendingPathComponent("\(lang).lproj/Localizable.strings").path) as? [String: String],
                "missing App/\(lang).lproj/Localizable.strings"
            )
            for key in ["ring_notification_title", "ring_notification_body"] {
                XCTAssertEqual(appStrings[key], localized[key], "\(lang) App Localizable.strings drift for \(key)")
            }

            let appInfo = try XCTUnwrap(
                NSDictionary(contentsOfFile: appDir.appendingPathComponent("\(lang).lproj/InfoPlist.strings").path) as? [String: String],
                "missing App/\(lang).lproj/InfoPlist.strings"
            )
            for key in ["CFBundleDisplayName", "NSLocationWhenInUseUsageDescription",
                        "NSLocationAlwaysAndWhenInUseUsageDescription", "NSAlarmKitUsageDescription"] {
                let value = try XCTUnwrap(appInfo[key], "App/\(lang).lproj/InfoPlist.strings missing \(key)")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "App/\(lang).lproj/InfoPlist.strings blank \(key)")
            }

            let ringInfo = try XCTUnwrap(
                NSDictionary(contentsOfFile: ringExtDir.appendingPathComponent("\(lang).lproj/InfoPlist.strings").path) as? [String: String],
                "missing Extensions/RingService/\(lang).lproj/InfoPlist.strings"
            )
            XCTAssertEqual(ringInfo["NSAlarmKitUsageDescription"], appInfo["NSAlarmKitUsageDescription"],
                           "RingService/\(lang).lproj NSAlarmKitUsageDescription drift")
        }
    }

    /// #1148 (Karim's rule): no SwiftUI view or extension may hardcode a user-visible string literal.
    /// Mutant: replace `Text(L10n.tr("ring_title"))` with `Text("Ringing")` in `RingView.swift` -> this test fails.
    func testNoSwiftUIViewOrExtensionHardcodesUserVisibleLiterals() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dirs = [
            "App",
            "Extensions/Monitor",
            "Extensions/RingService",
            "Extensions/ShieldAction",
            "Extensions/ShieldConfiguration",
            "Sources/FamilyShieldAgent",
        ]
        let blockComments = try NSRegularExpression(pattern: #"/\*.*?\*/"#, options: [.dotMatchesLineSeparators])
        let lineComments = try NSRegularExpression(pattern: #"//[^\n]*"#)
        let hardcodedUI = try NSRegularExpression(
            pattern: #"\b(Text|Button|Label|Toggle|Section|TextField|SecureField|NavigationLink|LabeledContent|DisclosureGroup|navigationTitle)\s*\(\s*""#
        )

        var violations: [String] = []
        for dir in dirs {
            let url = root.appendingPathComponent(dir)
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
            for file in files {
                var code = try String(contentsOf: file, encoding: .utf8)
                code = blockComments.stringByReplacingMatches(in: code, range: NSRange(code.startIndex..., in: code), withTemplate: "")
                code = lineComments.stringByReplacingMatches(in: code, range: NSRange(code.startIndex..., in: code), withTemplate: "")
                for match in hardcodedUI.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                    let snippet = Range(match.range, in: code).map { String(code[$0]) } ?? ""
                    violations.append("\(dir)/\(file.lastPathComponent): \(snippet)")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "hardcoded user-visible SwiftUI literals found: \(violations)")
    }

    /// #1148 (Kimi-Mac 7522673258): every Urdu (RTL) string that mixes a Latin token with a digit or `%d`-style
    /// specifier, or carries multiple `%d` counts separated by middots, must isolate those runs with FSI/PDI
    /// (`U+2068`..`U+2069`) so bidi reordering cannot flip `(HTTP 500)` or `4-8` or `groups_counts`.
    /// Mutant: strip FSI/PDI from `pair_error_http` or `groups_counts` in `ur.lproj/Localizable.strings` -> fails.
    func testUrduMixedLatinAndNumericStringsUseBidiIsolation() throws {
        let ur = try table("ur")
        let fsi = "\u{2068}"
        let pdi = "\u{2069}"
        let latin = try NSRegularExpression(pattern: #"[A-Za-z]{2,}"#)
        let numOrIntSpec = try NSRegularExpression(pattern: #"[0-9]|%(\d+\$)?d"#)
        let intSpec = try NSRegularExpression(pattern: #"%(\d+\$)?d"#)

        var checked = 0
        var violations: [String] = []
        for (key, value) in ur.sorted(by: { $0.key < $1.key }) {
            let range = NSRange(value.startIndex..., in: value)
            let hasLatin = latin.firstMatch(in: value, range: range) != nil
            let hasNum = numOrIntSpec.firstMatch(in: value, range: range) != nil
            let multiInt = intSpec.matches(in: value, range: range).count >= 2
            guard (hasLatin && hasNum) || multiInt else { continue }
            checked += 1
            let fsiCount = value.filter { String($0) == fsi }.count
            let pdiCount = value.filter { String($0) == pdi }.count
            if fsiCount == 0 || fsiCount != pdiCount {
                violations.append("\(key) (fsi=\(fsiCount), pdi=\(pdiCount))")
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 7, "expected at least the 7 mixed Latin/numeric Urdu strings")
        XCTAssertTrue(violations.isEmpty, "Urdu RTL strings missing balanced FSI/PDI isolation: \(violations)")
    }
}
