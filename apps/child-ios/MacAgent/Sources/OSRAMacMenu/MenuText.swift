import Foundation
import OSRAMacMenuLink

/// The menu's words, from the string files only (seven languages).
public struct MenuText {
    public static let languages = ["en", "ar", "fr", "id", "ms", "tr", "ur"]

    private let bundle: Bundle
    public let language: String
    private let hours: Locale.HourCycle

    /// The Mac's language, or a given one for the tests and the Bureaus' pictures.
    /// `hours`: the Mac's own 12 or 24-hour clock.
    public init(language: String? = nil, hours: Locale.HourCycle = Locale.autoupdatingCurrent.hourCycle) {
        self.hours = hours
        let chosen = language ?? Bundle.module.preferredLocalizations.first ?? "en"
        self.language = chosen
        bundle = Bundle.module.path(forResource: chosen, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
    }

    public var isRightToLeft: Bool { Locale.Language(identifier: language).characterDirection == .rightToLeft }

    /// Nil for a line that is missing or still waits for its Bureau, so a key is never shown to a child.
    func line(_ key: String) -> String? {
        let text = bundle.localizedString(forKey: key, value: nil, table: nil)
        guard !text.isEmpty, text != key else { return nil }
        // A line that begins with a Latin word, such as "SOS", would be laid out from the left (UI/UX Bureau, 25 Dec).
        return isRightToLeft ? "\u{200F}" + text : text
    }

    func title(_ notice: ScreenNotice) -> String {
        switch notice.reason {
        case .open: return ""
        case .locked: return line("lock_locked_title") ?? ""
        case .bedtime:
            return line("bedtime_title")
                ?? String(format: line("block_window_line") ?? "", line("block_window_bedtime") ?? "", clock(notice.until))
        }
    }

    func detail(_ notice: ScreenNotice) -> String? {
        switch notice.reason {
        case .open: return nil
        case .locked: return line("lock_locked_body")
        case .bedtime: return line("bedtime_body").map { String(format: $0, clock(notice.until)) }
        }
    }

    /// "07:00" from the rules as this Mac's clock shows it, always with the digits 0 to 9.
    func clock(_ time: String) -> String {
        // A 24-hour clock keeps the rules' own "07:00".
        if hours == .zeroToTwentyThree || hours == .oneToTwentyFour { return time }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.timeZone = .gmt
        reader.dateFormat = "HH:mm"
        guard let date = reader.date(from: time) else { return time }
        var parts = Locale.Components(identifier: language)
        parts.hourCycle = hours
        parts.numberingSystem = Locale.NumberingSystem("latn")
        let writer = DateFormatter()
        writer.locale = Locale(components: parts)
        writer.timeZone = .gmt
        writer.setLocalizedDateFormatFromTemplate("jmm")
        return writer.string(from: date)
    }

    func reason(_ app: ClosedApp) -> String {
        if app.isLimit { return line("app_limit_reached").map { String(format: $0, app.name) } ?? "" }
        return app.routine.isEmpty ? line("block_title_blocked") ?? ""
            : String(format: line("block_window_line") ?? "", app.routine, clock(app.until))
    }

    /// Only for an app that was open: it closes in a few seconds. Nil in a language that waits for its Bureau.
    func saveNow(_ app: ClosedApp) -> String? { app.wasOpen ? line("closed_app_save_now") : nil }

    func problem(_ problem: PairingState.Problem) -> String? {
        switch problem {
        case .wrongCode: return line("pair_parent_error_invalid")
        case .codeInUse: return line("pair_parent_error_claimed")
        case .declined: return line("pair_parent_error_denied")
        case .expired: return line("pair_parent_error_expired")
        case .noConsent: return line("pair_parent_error_consent")
        case .failed: return line("pair_error_failed")
        }
    }

    func title(_ status: SosStatus) -> String {
        switch status.phase {
        case .idle: return line("sos_need_help") ?? ""
        // The seconds go in as text: the system would draw a number in Arabic digits, and OSRA uses 0 to 9.
        case .counting: return String(format: line("sos_sending") ?? "%@", String(status.secondsLeft))
        case .sending: return line("sos_sending_title") ?? ""
        case .waiting: return line("sos_not_sent_yet_title") ?? ""
        case .sent: return line("sos_sent_title") ?? ""
        case .refused, .expired: return line("sos_not_sent_title") ?? ""
        }
    }

    func detail(_ status: SosStatus) -> String? {
        switch status.phase {
        case .idle, .sending: return nil
        case .counting: return line("sos_stay_calm")
        case .waiting: return line("sos_not_sent_yet_body")
        case .sent: return line("sos_sent_body")
        case .refused: return line("sos_refused_body")
        case .expired: return line("sos_expired_body")
        }
    }
}
