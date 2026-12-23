import Foundation

// The app's two languages. The French text is the key: `tr("Rien ne t’attend.")` gives it back in French, its English
// translation in English (L10nEnglish.table), the French itself when a translation is missing. %@ and %d placeholders
// as in String(format:): `tr("#%d remis comme avant", id)`.
// The language: config "language" ("fr" or "en"); unset, the Mac's (French when its first language is French).
public enum L10n {
  public static let languages = ["en", "fr"]

  nonisolated(unsafe) public static var language: String = initial()

  static func initial() -> String {
    if let l = CrewConfig.string("language")?.lowercased(), languages.contains(l) { return l }
    return Locale.preferredLanguages.first?.hasPrefix("fr") == true ? "fr" : "en"
  }

  // The language read again from the config, after another app changed it.
  public static func reload() {
    CrewConfig.reload()
    language = initial()
  }

  public static var isEnglish: Bool { language == "en" }

  // Dates and numbers shown in the UI follow the app's language.
  public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "fr_FR") }

  // A quoted value (a button's name, a typed text) in the language's quotes: « Enregistrer », “Save”.
  public static func quoted(_ s: String) -> String { isEnglish ? "“\(s)”" : "« \(s) »" }

  public static func tr(_ fr: String) -> String {
    isEnglish ? (L10nEnglish.table[fr] ?? fr) : fr
  }
}

public func tr(_ fr: String) -> String { L10n.tr(fr) }

public func tr(_ fr: String, _ args: CVarArg...) -> String { String(format: L10n.tr(fr), arguments: args) }
