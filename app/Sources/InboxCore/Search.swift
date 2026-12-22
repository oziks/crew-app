import Foundation

// The panel's search: free words plus `key:value` filters, all of them required.
//   pr:23614 pr:any pr:none · agent:blocked|waiting|failed|working|open|paused|any|none|fix|analyse
//   notion:open|closed|<part of the status> · is:unread|read|stale|todo|doing|you|done|ignored|closed|open|muted
//   tag:<part of the tag> · parent:any|none|<word> · by:<name> (who raised it) · people:<name> (anyone on it) · event:mention|comment|assigned|status|new|manual · age:>3j|<2h|>30m · #120
// A comma means "or" (agent:waiting,failed), a leading "-" negates (-agent:any).
public struct SearchQuery: Equatable {
  public struct Term: Equatable {
    public var key: String
    public var values: [String]
    public var negated: Bool
    public var text: String { (negated ? "-" : "") + key + ":" + values.joined(separator: ",") }
  }

  public var terms: [Term] = []
  public var words: [String] = []

  public static let keys = ["agent", "notion", "pr", "is", "tag", "parent", "by", "people", "event", "age"]

  public static func parse(_ s: String) -> SearchQuery {
    var q = SearchQuery()
    for raw in s.split(whereSeparator: \.isWhitespace).map(String.init) {
      var token = raw
      let negated = token.hasPrefix("-") && token.count > 1
      if negated { token.removeFirst() }
      if token.hasPrefix("#"), Int(token.dropFirst()) != nil {
        q.terms.append(Term(key: "id", values: [String(token.dropFirst())], negated: negated))
        continue
      }
      if let colon = token.firstIndex(of: ":") {
        let key = normalize(String(token[..<colon]))
        let value = String(token[token.index(after: colon)...])
        if keys.contains(key) && !value.isEmpty {
          q.terms.append(Term(key: key, values: value.split(separator: ",").map { normalize(String($0)) }, negated: negated))
          continue
        }
      }
      q.words.append(normalize(raw))
    }
    return q
  }

  public var isEmpty: Bool { terms.isEmpty && words.isEmpty }

  // Closed tickets only show when the search could be looking for one.
  public var wantsClosed: Bool {
    !words.isEmpty || terms.contains { t in
      !t.negated && (t.key == "id" || (t.key == "pr" && !t.values.contains("none"))
        || (t.key == "is" && t.values.contains { ["done", "ignored", "closed"].contains($0) }))
    }
  }

  public func matches(_ t: Topic) -> Bool {
    let hay = SearchQuery.normalize("\(t.title) #\(t.id)")
    for w in words {
      let bare = w.hasPrefix("#") ? String(w.dropFirst()) : w
      let viaPR = bare.count >= 2 && t.prs.contains { String($0.number).hasPrefix(bare) }
      if !hay.contains(w) && !viaPR { return false }
    }
    for term in terms where term.values.contains(where: { SearchQuery.test(term.key, $0, t) }) == term.negated {
      return false
    }
    return true
  }

  // The PR the search names (pr:2361, or a bare number), to show on its row.
  public func matchedPR(_ t: Topic) -> PR? {
    let wanted = terms.filter { $0.key == "pr" && !$0.negated }.flatMap(\.values) + words.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
    return t.prs.first { pr in wanted.contains { $0.count >= 2 && Int($0) != nil && String(pr.number).hasPrefix($0) } }
  }

  static func test(_ key: String, _ v: String, _ t: Topic) -> Bool {
    let rank = t.best?.rank ?? 0
    switch key {
    case "id": return String(t.id) == v
    case "pr":
      switch v {
      case "any", "oui", "yes": return !t.prs.isEmpty
      case "none", "aucune", "no": return t.prs.isEmpty
      default: return t.prs.contains { $0.matches(v) }
      }
    case "agent":
      switch v {
      case "any", "oui": return !t.agents.isEmpty
      case "none", "aucun": return t.agents.isEmpty
      case "blocked", "bloque": return rank >= 4
      case "waiting", "attend", "input": return rank == 5
      case "failed", "echec": return rank == 4
      case "working", "travaille": return rank == 3
      case "open", "ouvert": return rank == 2
      case "paused", "pause", "closed": return !t.agents.isEmpty && rank == 1
      default: return t.agents.contains { normalize($0.kind).hasPrefix(v) }
      }
    case "notion":
      switch v {
      case "open", "ouvert": return !t.notionClosed
      case "closed", "ferme", "done": return t.notionClosed
      default: return normalize(t.notionStatus).contains(v)
      }
    case "is":
      switch v {
      case "unread", "nonlu": return t.unread
      case "read", "lu": return !t.unread
      case "stale", "endormi": return t.stale
      case "todo", "afaire": return t.state == "triaged"
      case "doing", "encours": return t.state == "doing"
      case "you", "atoi": return t.section == "you"
      case "done", "termine": return t.state == "done"
      case "ignored", "ignore": return t.state == "ignored"
      case "closed", "clos": return t.closed
      case "open": return !t.closed
      case "muted": return t.muted
      default: return false
      }
    case "tag": return normalize(t.tag ?? "").contains(v)
    case "parent":
      switch v {
      case "any": return t.parent != nil
      case "none": return t.parent == nil
      default: return normalize(t.parent ?? "").contains(v)
      }
    case "by": return (t.by ?? []).contains { normalize($0).contains(v) }
    case "people": return (t.people ?? []).contains { normalize($0).contains(v) }
    case "event":
      let k = v == "new" ? "new_ticket" : v
      return t.kind == k || (v == "agent" && !t.agents.isEmpty)
    case "age":
      guard let (op, minutes) = age(v) else { return false }
      return op == ">" ? t.minutes > minutes : t.minutes < minutes
    default: return false
    }
  }

  // ">3j", "<2h", ">30m" (j or d for days) → comparison and minutes.
  static func age(_ v: String) -> (Character, Int)? {
    guard let op = v.first, op == ">" || op == "<" else { return nil }
    var s = v.dropFirst()
    guard let unit = s.last else { return nil }
    let factor: Int
    switch unit {
    case "m": factor = 1
    case "h": factor = 60
    case "j", "d": factor = 1440
    default:
      guard unit.isNumber else { return nil }
      factor = 1440
      s.append("j")
    }
    guard let n = Int(s.dropLast()) else { return nil }
    return (op, n * factor)
  }

  // Lowercase, without accents: "Échec" matches "echec".
  static func normalize(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
  }
}

// What the search field offers while typing: keys, then their values; ready-made combinations on an empty field.
public struct Suggestion: Equatable, Identifiable {
  public var label: String
  public var hint: String
  public var query: String // the whole search once accepted
  public var id: String { query + label }
}

extension SearchQuery {
  public static let values: [String: [(String, String)]] = [
    "agent": [("blocked", "attend ou en échec"), ("waiting", "attend ta réponse"), ("failed", "en échec"),
              ("working", "travaille"), ("paused", "en pause, reprenable"), ("any", "au moins un agent"),
              ("none", "aucun agent"), ("fix", "agent fix"), ("analyse", "agent analyse")],
    "notion": [("open", "pas fermé dans Notion"), ("closed", "fermé dans Notion"), ("review", "statut contenant « review »")],
    "pr": [("any", "au moins une PR"), ("none", "aucune PR"), ("open", "PR ouverte"), ("draft", "PR en brouillon"),
           ("failing", "checks en échec"), ("changes", "changements demandés"), ("approved", "approuvée"),
           ("merged", "fusionnée"), ("closed", "fermée")],
    "is": [("unread", "non lu"), ("stale", "sans nouvelle depuis 3 j"), ("todo", "à faire"), ("doing", "en cours"),
           ("you", "dans À toi"), ("done", "terminé"), ("ignored", "ignoré"), ("closed", "terminé ou ignoré"), ("muted", "auteur en sourdine")],
    "event": [("mention", "dernier événement : mention"), ("comment", "commentaire"), ("assigned", "assignation"),
              ("status", "changement de statut"), ("new", "nouveau ticket"), ("manual", "ajouté à la main")],
    "age": [(">3j", "plus de 3 jours"), ("<1h", "moins d’une heure"), (">1j", "plus d’un jour")],
    "tag": [],
    "parent": [("any", "a un ticket parent"), ("none", "sans parent")],
    "by": [],
    "people": [],
  ]

  static let keyHints: [String: String] = [
    "agent": "état de l’agent", "notion": "statut Notion", "pr": "numéro, présence ou statut de PR", "is": "état dans l’inbox",
    "tag": "tag du titre", "parent": "mot du ticket parent", "by": "qui l’a remonté", "people": "personne sur le ticket", "event": "dernier événement", "age": "dernière activité",
  ]

  public static let presets: [(String, String)] = [
    ("Ce qui m’attend", "agent:blocked"),
    ("À clore", "notion:closed is:open"),
    ("Non lus sans agent", "is:unread agent:none"),
    ("Endormis", "is:stale"),
    ("En cours avec PR", "is:doing pr:any"),
    ("Mentions", "event:mention"),
  ]

  // by: and people: offer the names found on open tickets (done and ignored ones left out, so someone with nothing
  // left is not offered), most frequent first, as their first name.
  static func names(_ key: String, in topics: [Topic]) -> [(String, String)] {
    var count: [String: (name: String, n: Int)] = [:]
    for t in topics where !t.closed {
      for name in Set((key == "by" ? t.by : t.people) ?? []) {
        let v = normalize(String(name.split(separator: " ").first ?? ""))
        guard !v.isEmpty else { continue }
        count[v] = (count[v]?.name ?? name, (count[v]?.n ?? 0) + 1)
      }
    }
    return count.sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }
      .map { ($0.key, "\($0.value.name) · \($0.value.n) ticket\($0.value.n > 1 ? "s" : "") en cours") }
  }

  public static func suggestions(for input: String, topics: [Topic] = []) -> [Suggestion] {
    if input.trimmingCharacters(in: .whitespaces).isEmpty {
      return presets.map { Suggestion(label: $0.0, hint: $0.1, query: $0.1 + " ") }
    }
    if input.last?.isWhitespace == true { return [] }
    let head = input.split(whereSeparator: \.isWhitespace).dropLast().joined(separator: " ")
    let prefix = head.isEmpty ? "" : head + " "
    var token = String(input.split(whereSeparator: \.isWhitespace).last ?? "")
    let neg = token.hasPrefix("-") ? "-" : ""
    if !neg.isEmpty { token.removeFirst() }
    if let colon = token.firstIndex(of: ":") {
      let key = normalize(String(token[..<colon]))
      let typed = String(token[token.index(after: colon)...])
      let done = typed.split(separator: ",", omittingEmptySubsequences: false).dropLast().joined(separator: ",")
      let part = normalize(String(typed.split(separator: ",", omittingEmptySubsequences: false).last ?? ""))
      guard let fixed = values[key] else { return [] }
      let vals = key == "by" || key == "people" ? names(key, in: topics) : fixed
      return vals.filter { $0.0.hasPrefix(part) && $0.0 != part }.map { v in
        let value = done.isEmpty ? v.0 : done + "," + v.0
        return Suggestion(label: "\(neg)\(key):\(value)", hint: v.1, query: "\(prefix)\(neg)\(key):\(value) ")
      }
    }
    let t = normalize(token)
    guard !t.isEmpty else { return [] }
    return keys.filter { $0.hasPrefix(t) && $0 != t }.map {
      Suggestion(label: "\(neg)\($0):", hint: keyHints[$0] ?? "", query: "\(prefix)\(neg)\($0):")
    }
  }
}
