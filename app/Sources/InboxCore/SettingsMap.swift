import Foundation

// The settings' map: its groups (headings of the left list), their pages (one shown at a time), each page's sections,
// by the titles the page shows. The list's search and ⌘K find a page or a section by name or by its words (Palette
// places); a section asked for opens its page, scrolled to it.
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
        Section(title: "Apparence", words: "theme clair sombre"),
        Section(title: "Liens", words: "github notion chrome badges"),
      ]),
      Page(title: "Rappels", sections: [
        Section(title: "Mise en prod", words: "production deploy rappels"),
      ]),
    ]),
    Group(title: "Agents", pages: [
      Page(title: "Mémoire et autorisations", sections: [
        Section(title: "Ce que tes agents retiennent", words: "memoire memories souvenirs oublier autorisations consignes"),
      ]),
      Page(title: "Navigateur de test", sections: [
        Section(title: "Navigateur de test", words: "browser sites sessions connexion login autonomie chrome"),
      ]),
      Page(title: "Modèles", sections: [
        Section(title: "Modèle et effort", words: "models effort opus sonnet haiku reflexion assistant fix analyse pilote resumes"),
      ]),
      Page(title: "Téléphone", sections: [
        Section(title: "Téléphone", words: "phone iphone mobile pwa qr code appairer appairage autorisations demandes wifi"),
      ]),
    ]),
    Group(title: "Données", pages: [
      Page(title: "Notion", sections: [
        Section(title: "Statuts Notion", words: "status statut en cours review revue deploy deploiement base"),
      ]),
      Page(title: "GitHub", sections: [
        Section(title: "Revue après commit", words: "github pr review revue reviewer bot commit push relancer"),
      ]),
      Page(title: "Stockage", sections: [
        Section(title: "Nettoyage", words: "cleanup ttl disque worktrees captures screenshots supprimer jours"),
      ]),
    ]),
  ]

  public static var pages: [Page] { groups.flatMap(\.pages) }

  // The page a title opens: its own, a section's, or a group's first.
  public static func page(of title: String) -> String? {
    pages.first { $0.title == title || $0.sections.contains { $0.title == title } }?.title
      ?? groups.first { $0.title == title }?.pages.first?.title
  }

  // The pages the list's search keeps: by their title, their sections' titles or words, accents and case ignored.
  public static func pages(matching query: String) -> [Page] {
    let q = fold(query.trimmingCharacters(in: .whitespaces))
    guard !q.isEmpty else { return pages }
    return pages.filter { p in
      ([p.title] + p.sections.flatMap { [$0.title, $0.words] }).contains { fold($0).contains(q) }
    }
  }

  static func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

  // ⌘K's places: the tab, each page, each section that is not its page's namesake.
  public static let places: [Palette.Place] =
    [Palette.Place(target: .settings(nil), title: "Réglages", detail: pages.map(\.title).joined(separator: ", "), words: "settings preferences", symbol: "gearshape")]
    + pages.flatMap { p in
      [Palette.Place(target: .settings(p.title), title: p.title, detail: "Réglages", words: p.sections.count == 1 && p.sections[0].title == p.title ? p.sections[0].words : "", symbol: "gearshape")]
        + p.sections.filter { $0.title != p.title }
          .map { Palette.Place(target: .settings($0.title), title: $0.title, detail: "Réglages · " + p.title, words: $0.words, symbol: "gearshape") }
    }
}
