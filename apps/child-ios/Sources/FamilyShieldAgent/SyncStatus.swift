import Foundation

/// The home page's one big answer. A tick says "all fine", so it needs every permission and a recent contact
/// (UI/UX Bureau, 31 Dec 2026).
public enum HomeStatus: Equatable {
    case fine, somethingOff, outOfDate

    /// A missing permission comes first: the sentence under the title already says when the phone last synced.
    public static func of(_ sync: SyncStatus.State, missing: [SetupStep]) -> HomeStatus {
        guard missing.isEmpty else { return .somethingOff }
        if case .stale = sync { return .outOfDate }
        return .fine
    }

    public var title: String {
        switch self {
        case .fine: return L10n.tr("status_paired")
        case .somethingOff: return L10n.tr("setup_done_missing")
        case .outOfDate: return L10n.tr("status_out_of_date")
        }
    }
}

/// #602 items 3 and 4: what the status screen says about the last sync. "Paired" alone could not tell anyone
/// that the server had not been reached for hours; now the screen shows when it last synced, and turns amber
/// after `staleAfter`. Pure, with the clock and locale passed in.
public enum SyncStatus {
    /// Past this, the screen warns: a phone in use syncs on every open and on each push.
    public static let staleAfter: TimeInterval = 30 * 60

    public enum State: Equatable {
        case never
        case fresh(Date)
        case stale(Date)
    }

    public static func state(syncedAt: Date?, now: Date) -> State {
        guard let syncedAt else { return .never }
        return now.timeIntervalSince(syncedAt) > staleAfter ? .stale(syncedAt) : .fresh(syncedAt)
    }

    /// The line under "Paired", in `language` when given (tests), else the phone's language. iOS words the
    /// times ("2 minutes ago", "45 minutes"), so they are already in the phone's language.
    public static func text(_ state: State, now: Date, locale: Locale = .current, language: String? = nil) -> String {
        func tr(_ key: String, _ arg: String? = nil) -> String {
            if let language { return arg.map { L10n.tr(key, language: language, $0) } ?? L10n.tr(key, language: language) }
            return arg.map { L10n.tr(key, $0) } ?? L10n.tr(key)
        }
        func ago(_ at: Date) -> String {
            let relative = RelativeDateTimeFormatter()
            relative.locale = locale
            relative.unitsStyle = .full
            return westernDigits(relative.localizedString(for: min(at, now), relativeTo: now))
        }
        switch state {
        case .never:
            return tr("status_never_synced")
        case .fresh(let at):
            return tr("status_last_synced", ago(at))
        case .stale(let at):
            // Arabic bends the noun after "since", which a bare duration does not ("منذ ساعتان" is wrong), so its
            // sentence takes the relative time (Arabic Bureau, 24 Dec 2026).
            if (language ?? Bundle.module.preferredLocalizations.first ?? "").hasPrefix("ar") {
                return tr("status_sync_stale", ago(at))
            }
            let duration = DateComponentsFormatter()
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            duration.calendar = calendar
            duration.unitsStyle = .full
            duration.maximumUnitCount = 1
            duration.allowedUnits = [.day, .hour, .minute]
            let spoken = duration.string(from: max(0, now.timeIntervalSince(at))) ?? ""
            return tr("status_sync_stale", westernDigits(spoken))
        }
    }

    /// OSRA writes 0-9 in every language; a phone set to Egypt or Saudi Arabia would write "٤٥".
    static func westernDigits(_ text: String) -> String {
        text.map { character in
            character.isNumber ? character.wholeNumberValue.map(String.init) ?? String(character) : String(character)
        }.joined()
    }

    /// Whether a manual sync reached the server: a stored ruleset, or the server's own "consent withdrawn".
    public static func succeeded(_ outcome: RuleSyncer.Outcome) -> Bool {
        switch outcome {
        case .synced, .consentWithdrawn: return true
        case .notPaired, .failed: return false
        }
    }
}
