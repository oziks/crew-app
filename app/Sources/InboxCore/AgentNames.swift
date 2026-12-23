import Foundation

// Names the user gives their agents (a renamed tab), shared by the IDE and the panel through one defaults suite, so both
// show the same name. An empty name puts the kind back.
public enum AgentNames {
  // The demo puts its own suite here, so none of the user's names shows on its fictional agents.
  nonisolated(unsafe) public static var store = UserDefaults(suiteName: "local.notion-inbox.shared") ?? .standard
  static let key = "agentNames"

  public static func all() -> [Int: String] {
    let raw = store.dictionary(forKey: key) as? [String: String] ?? [:]
    return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Int(k).map { ($0, v) } })
  }

  public static func name(_ id: Int) -> String? { all()[id] }

  // What an agent is called everywhere: the name the user gave it, else their first own message to it, else its kind and
  // its number ("fix #41"), so two agents of a ticket never read the same.
  public static func display(_ id: Int, kind: String, label: String?, startedAt: String?, custom: String? = nil) -> String {
    if let n = custom ?? name(id) { return n }
    if kind == "tickets" { return tr("Nouveaux tickets #%d", id) } // its first message is the drafting prompt, not the user's words
    if let l = label?.trimmingCharacters(in: .whitespaces), !l.isEmpty { return l }
    return kind == "chat" ? tr("discussion #%d", id) : "\(kind) #\(id)"
  }

  public static func set(_ id: Int, _ name: String) {
    var raw = store.dictionary(forKey: key) as? [String: String] ?? [:]
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    raw["\(id)"] = clean.isEmpty ? nil : String(clean.prefix(40))
    store.set(raw, forKey: key)
  }
}
