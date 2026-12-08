import Foundation

/// #732: the language OSRA Kids runs in, shared through the app group so the shield extension can follow a system
/// language change. The main app records it at launch and whenever the locale changes; the shield reads it first
/// (`ShieldText.resolvedLanguage`). If the app has not run since a language switch, the shield keeps the language
/// it last recorded until the app next opens.
public enum SharedLanguage {
    public static let key = "agent.uiLanguage"

    /// #1148: the languages shipped by the iOS child app and its extensions (single source of truth
    /// shared by `SharedLanguage`, `ShieldText`, and `RingServiceExtension`; French `fr` joins this list
    /// as soon as the French Bureau pack lands).
    public static let supportedLanguages: [String] = ["en", "ar", "tr", "ur", "id", "ms"]

    /// The shipped language for `preferences` (the app's own, which iOS refreshes when it relaunches the app).
    public static func language(for preferences: [String]) -> String {
        Bundle.preferredLocalizations(from: supportedLanguages, forPreferences: preferences).first ?? "en"
    }

    /// Records the language for `preferences` in the app group.
    public static func record(_ preferences: [String] = Locale.preferredLanguages,
                              defaults: UserDefaults? = UserDefaults(suiteName: AgentIdentityStore.suiteName)) {
        defaults?.set(language(for: preferences), forKey: key)
    }

    /// The last recorded language, if any.
    public static func stored(defaults: UserDefaults? = UserDefaults(suiteName: AgentIdentityStore.suiteName)) -> String? {
        defaults?.string(forKey: key)
    }
}
