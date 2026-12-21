import Foundation

/// Interface language (Settings → Appearance → Language). The whole interface is rebuilt when it changes.
enum AppLanguage: String, CaseIterable {
    case english = "en"
    case french = "fr"

    var displayName: String { self == .french ? "Français" : "English" }
    /// Language code for TMDb summaries.
    var tmdbCode: String { self == .french ? "fr-CA" : "en-US" }
    var locale: Locale { Locale(identifier: self == .french ? "fr_CA" : "en_CA") }
}

enum L10n {
    static let storageKey = "ui.language"

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .english
    }
}

/// Picks the English or French text for the current interface language.
func tr(_ english: String, _ french: String) -> String {
    L10n.current == .french ? french : english
}
