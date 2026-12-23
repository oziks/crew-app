import Foundation

// The Notion statuses Crew moves a ticket to as its work goes (engine/notion-status.mjs), per database: what the engine
// guessed from the names, what the user set over it, and what applies. The settings' "Statuts Notion" section.
public enum NotionStatuses {
  public struct Option: Decodable, Equatable, Sendable {
    public var name: String
    public var group: String?
    public init(name: String, group: String? = nil) { self.name = name; self.group = group }
  }

  public struct Database: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var options: [Option]
    public var guess: [String: String?]
    public var override: [String: String]
    public var roles: [String: String?]

    public init(id: String, title: String, options: [Option], guess: [String: String?], override: [String: String] = [:], roles: [String: String?]) {
      self.id = id; self.title = title; self.options = options; self.guess = guess; self.override = override; self.roles = roles
    }

    // The status a role moves to, nil: none.
    public func role(_ r: Role) -> String? { roles[r.rawValue] ?? nil }
    // Set by the user (none included), rather than guessed.
    public func isSet(_ r: Role) -> Bool { override[r.rawValue] != nil }

    // The row's value: the status, or "Aucun".
    public func value(_ r: Role) -> String { role(r) ?? NotionStatuses.none }

    // Its menu: "Aucun" then the database's statuses, each stored as the user would set it ("" for none).
    public var choices: [(String, String)] { [("", NotionStatuses.none)] + options.map { ($0.name, $0.name) } }

    // The row's detail: when it applies, then whether the name was guessed.
    public func detail(_ r: Role) -> String {
      r.when + (isSet(r) ? "" : role(r) == nil ? tr(" · aucun statut ne ressemble") : tr(" · deviné du nom"))
    }
  }

  public enum Role: String, CaseIterable, Sendable {
    case doing, review, nextDeploy = "next_deploy"
    public var label: String {
      switch self { case .doing: return tr("En cours"); case .review: return tr("En revue"); case .nextDeploy: return tr("Prochain déploiement") }
    }
    // When Crew moves the ticket there.
    public var when: String {
      switch self {
      case .doing: return tr("Quand tu lances un fix, directement")
      case .review: return tr("Carte quand une PR s’ouvre")
      case .nextDeploy: return tr("Carte quand toutes ses PR sont mergées")
      }
    }
  }

  public static var none: String { tr("Aucun") }

  public static func decode(_ data: Data) throws -> [Database] {
    struct R: Decodable { var databases: [Database] }
    return try JSONDecoder().decode(R.self, from: data).databases
  }
}
