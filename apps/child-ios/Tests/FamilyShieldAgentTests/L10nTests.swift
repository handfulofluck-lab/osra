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
}
