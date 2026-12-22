import Foundation

// The model and effort each use of the engine runs with (engine/models.mjs): its default, what the user set over it, and
// what applies. The settings' "Modèles" group.
public enum AgentModels {
  public struct Choice: Decodable, Equatable, Sendable {
    public var model: String
    public var effort: String
    public init(model: String, effort: String) { self.model = model; self.effort = effort }
  }
  public struct Override: Decodable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public init(model: String? = nil, effort: String? = nil) { self.model = model; self.effort = effort }
  }

  public enum Field: String, Sendable { case model, effort }

  public struct Use: Decodable, Equatable, Sendable, Identifiable {
    public var use: String
    public var `default`: Choice
    public var override: Override
    public var choice: Choice
    public var id: String { use }

    public init(use: String, default d: Choice, override: Override = .init(), choice: Choice? = nil) {
      self.use = use; self.default = d; self.override = override; self.choice = choice ?? d
    }

    public var label: String { AgentModels.uses.first { $0.0 == use }?.1 ?? use }
    // The row's detail: what this use does, then whether it runs as by default.
    public var detail: String {
      let what = AgentModels.uses.first { $0.0 == use }?.2 ?? ""
      return what + (isSet ? "" : " · par défaut")
    }
    // Set by the user (model or effort), rather than the default.
    public var isSet: Bool { override.model != nil || override.effort != nil }

    public func value(_ f: Field) -> String {
      f == .model ? AgentModels.name(choice.model, in: AgentModels.models) : AgentModels.name(choice.effort, in: AgentModels.efforts)
    }
    // Its menu: every value, the default one said so. Picking the default puts the default back (no override kept).
    public func choices(_ f: Field) -> [(String, String)] {
      let d = f == .model ? self.default.model : self.default.effort
      return (f == .model ? AgentModels.models : AgentModels.efforts).map { ($0.0, $0.1 + ($0.0 == d ? " · par défaut" : "")) }
    }
  }

  // id, label, in the order the menus list them.
  public static let models = [("claude-opus-5-5", "Opus 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-haiku-5-5", "Haiku 5.5")]
  public static let efforts = [("low", "Faible"), ("medium", "Moyen"), ("high", "Élevé"), ("xhigh", "Très élevé"), ("max", "Max")]
  // The engine's uses: id, row name, what it does.
  public static let uses = [
    ("assistant", "Assistant Crew", "Tes conversations avec Crew, ⌘J"),
    ("fix", "Fix", "Corrige le ticket et ouvre la PR"),
    ("analyse", "Analyse", "Lit le code et propose un plan, sans rien modifier"),
    ("chat", "Agent libre", "L’agent que tu lances sur un ticket pour en parler"),
    ("pilot", "Pilote", "Organise une file et lance un agent par ticket"),
    ("tickets", "Découpage en tickets", "Découpe un texte en brouillons de tickets Notion"),
    ("summary", "Résumés de tickets", "Le résumé en tête de chaque ticket, en un tour"),
    ("subagent", "Sous-agents", "Ce que tes agents délèguent ; ils demandent plus au besoin"),
    ("subagent_medium", "Sous-agents renforcés", "Un sous-agent relancé parce qu’il a demandé plus d’effort"),
  ]

  static func name(_ id: String, in list: [(String, String)]) -> String { list.first { $0.0 == id }?.1 ?? id }

  public static let note = "Un changement vaut pour le prochain agent lancé, et pour le prochain message d’une conversation déjà ouverte."

  public static func decode(_ data: Data) throws -> [Use] {
    struct R: Decodable { var uses: [Use] }
    return try JSONDecoder().decode(R.self, from: data).uses
  }
}
