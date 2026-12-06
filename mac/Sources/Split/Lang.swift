import Foundation

/// English / French. Each text is written in both languages where it is used: tr("English", "Français").
/// The macOS language is used unless the user picked one in the menu (Language).
enum Lang {
    /// "auto", "en" or "fr" (stored in the settings).
    static var setting: String {
        get { UserDefaults.standard.string(forKey: "language") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }

    static var isFrench: Bool {
        switch setting {
        case "fr": return true
        case "en": return false
        default: return (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("fr")
        }
    }
}

func tr(_ en: String, _ fr: String) -> String { Lang.isFrench ? fr : en }

/// "1 free zone" / "2 free zones".
func freeZones(_ n: Int) -> String {
    n == 1 ? tr("1 free zone", "1 emplacement libre") : tr("\(n) free zones", "\(n) emplacements libres")
}
