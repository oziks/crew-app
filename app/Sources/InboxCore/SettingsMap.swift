import Foundation

// The settings' map: its groups (headings of the left list), their pages (one shown at a time), each page's sections,
// by the titles the page shows. The list's search and ⌘K find a page or a section by name or by its words (Palette
// places); a section asked for opens its page, scrolled to it. Titles are French, the ids the page and ⌘K go by; they
// are shown through tr(), and the search matches both languages.
public enum SettingsMap {
  public struct Section: Equatable, Sendable {
    public var title: String
    public var words: String // what else the user may type to find it
  }
  public struct Page: Equatable, Sendable {
    public var title: String
    public var sections: [Section]
  }
  public struct Group: Equatable, Sendable {
    public var title: String
    public var pages: [Page]
  }

  public static let groups: [Group] = [
    Group(title: "App", pages: [
      Page(title: "Général", sections: [
        Section(title: "Apparence", words: "theme clair sombre appearance light dark"),
        Section(title: "Langue", words: "language langue english anglais francais french agents ai ia"),
        Section(title: "Liens", words: "github notion chrome badges links"),
      ]),
      Page(title: "Rappels", sections: [
        Section(title: "Mise en prod", words: "production deploy rappels reminders release"),
      ]),
    ]),
    Group(title: "Agents", pages: [
      Page(title: "Mémoire et autorisations", sections: [
        Section(title: "Ce que tes agents retiennent", words: "memoire memories souvenirs oublier autorisations consignes forget permissions instructions"),
      ]),
      Page(title: "Navigateur de test", sections: [
        Section(title: "Navigateur de test", words: "browser sites sessions connexion login autonomie chrome autonomy test"),
      ]),
      Page(title: "Modèles", sections: [
        Section(title: "Modèle et effort", words: "models effort opus sonnet haiku reflexion assistant fix analyse pilote resumes thinking analysis pilot summaries"),
      ]),
      Page(title: "Téléphone", sections: [
        Section(title: "Téléphone", words: "phone iphone mobile pwa qr code appairer appairage autorisations demandes wifi pair pairing permissions requests"),
      ]),
    ]),
    Group(title: "Données", pages: [
      Page(title: "Notion", sections: [
        Section(title: "Statuts Notion", words: "status statut en cours review revue deploy deploiement base statuses in progress database"),
      ]),
      Page(title: "GitHub", sections: [
        Section(title: "Revue après commit", words: "github pr review revue reviewer bot commit push relancer rerequest"),
      ]),
      Page(title: "Stockage", sections: [
        Section(title: "Nettoyage", words: "cleanup ttl disque worktrees captures screenshots supprimer jours storage disk delete days"),
      ]),
    ]),
  ]

  public static var pages: [Page] { groups.flatMap(\.pages) }

  // The page a title opens: its own, a section's, or a group's first.
  public static func page(of title: String) -> String? {
    pages.first { $0.title == title || $0.sections.contains { $0.title == title } }?.title
      ?? groups.first { $0.title == title }?.pages.first?.title
  }

  // The pages the list's search keeps: by their title, their sections' titles (French or shown) or words, accents and
  // case ignored.
  public static func pages(matching query: String) -> [Page] {
    let q = fold(query.trimmingCharacters(in: .whitespaces))
    guard !q.isEmpty else { return pages }
    return pages.filter { p in
      ([p.title, tr(p.title)] + p.sections.flatMap { [$0.title, tr($0.title), $0.words] }).contains { fold($0).contains(q) }
    }
  }

  static func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

  // ⌘K's places: the tab, each page, each section that is not its page's namesake. Shown in the app's language, the
  // French title kept in the words so both find it.
  public static var places: [Palette.Place] {
    [Palette.Place(target: .settings(nil), title: tr("Réglages"), detail: pages.map { tr($0.title) }.joined(separator: ", "), words: "réglages settings preferences", symbol: "gearshape")]
      + pages.flatMap { p in
        [Palette.Place(target: .settings(p.title), title: tr(p.title), detail: tr("Réglages"),
                       words: p.title + " " + (p.sections.count == 1 && p.sections[0].title == p.title ? p.sections[0].words : ""), symbol: "gearshape")]
          + p.sections.filter { $0.title != p.title }
            .map { Palette.Place(target: .settings($0.title), title: tr($0.title), detail: tr("Réglages · %@", tr(p.title)), words: $0.title + " " + $0.words, symbol: "gearshape") }
      }
  }
}
