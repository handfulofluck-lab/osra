import Foundation
import OSRAMacMenuLink

/// The menu's words, from the string files only (seven languages).
public struct MenuText {
    public static let languages = ["en", "ar", "fr", "id", "ms", "tr", "ur"]

    private let bundle: Bundle
    public let language: String

    /// The Mac's language, or a given one for the tests and the Bureaus' pictures.
    public init(language: String? = nil) {
        let chosen = language ?? Bundle.module.preferredLocalizations.first ?? "en"
        self.language = chosen
        bundle = Bundle.module.path(forResource: chosen, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
    }

    public var isRightToLeft: Bool { Locale.Language(identifier: language).characterDirection == .rightToLeft }

    /// Nil for a line that is missing or still waits for its Bureau, so a key is never shown to a child.
    func line(_ key: String) -> String? {
        let text = bundle.localizedString(forKey: key, value: nil, table: nil)
        return text.isEmpty || text == key ? nil : text
    }

    func title(_ notice: ScreenNotice) -> String {
        switch notice.reason {
        case .open: return ""
        case .locked: return line("lock_locked_title") ?? ""
        case .bedtime: return String(format: line("block_window_line") ?? "", line("block_window_bedtime") ?? "", notice.until)
        }
    }

    func detail(_ notice: ScreenNotice) -> String? {
        notice.reason == .locked ? line("lock_locked_body") : nil
    }

    func reason(_ app: ClosedApp) -> String {
        app.routine.isEmpty ? line("block_title_blocked") ?? ""
            : String(format: line("block_window_line") ?? "", app.routine, app.until)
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
