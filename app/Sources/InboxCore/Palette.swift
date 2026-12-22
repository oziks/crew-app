import Foundation

// ⌘K in Crew: one list to go to or do anything. Empty, the open ticket's actions then the recent tabs; typed, the
// matches grouped as Actions, Tickets, Agents, PR, Espaces, Réglages. Tickets go through the panel's search
// (SearchQuery: words, #147, key:value filters) and keep the panel's order. Pure, so `checks` tests it.
public enum Palette {
  public enum Target: Hashable, Sendable {
    case action(String) // a TicketAction's id, on the open ticket
    case ticket(Int)
    case agent(Int) // its ticket with its tab in front, or its own page
    case pilot(Int)
    case space(String) // a Scope's rawValue
    case settings(String?) // the settings' tab, scrolled to that section
  }

  public struct Hit: Identifiable, Equatable, Sendable {
    public var id: String
    public var target: Target
    public var title: String
    public var detail: String
    public var kind: String // on the right: the agent's kind, the ticket's state, "Espace"…
    public var symbol: String // SF Symbol on the left
    public var key: String // an action's own shortcut, "" for none
    public init(id: String, target: Target, title: String, detail: String = "", kind: String = "", symbol: String = "", key: String = "") {
      self.id = id; self.target = target; self.title = title; self.detail = detail; self.kind = kind; self.symbol = symbol; self.key = key
    }
  }

  public struct Group: Identifiable, Equatable, Sendable {
    public var title: String
    public var hits: [Hit]
    public var id: String { title }
  }

  // An agent as the palette lists it: its display name (AgentNames.display), its state in words.
  public struct AgentEntry: Equatable, Sendable {
    public var id: Int
    public var topicId: Int?
    public var kind: String
    public var name: String
    public var state: String
    public var live: Bool
    public init(id: Int, topicId: Int?, kind: String, name: String, state: String, live: Bool) {
      self.id = id; self.topicId = topicId; self.kind = kind; self.name = name; self.state = state; self.live = live
    }
  }

  // A place found by its name and a few words: a space, a settings section.
  public struct Place: Equatable, Sendable {
    public var target: Target
    public var title: String
    public var detail: String
    public var words: String
    public var symbol: String
    public init(target: Target, title: String, detail: String = "", words: String = "", symbol: String) {
      self.target = target; self.title = title; self.detail = detail; self.words = words; self.symbol = symbol
    }
  }

  public static let limit = 8 // rows per group, so a broad word still shows every group

  public static func groups(query: String, actions: [Hit], recent: [Hit], topics: [Topic], agents: [AgentEntry],
                            spaces: [Place], settings: [Place]) -> [Group] {
    let raw = query.trimmingCharacters(in: .whitespaces)
    if raw.isEmpty {
      return [Group(title: "Actions", hits: actions), Group(title: "Onglets récents", hits: recent)].filter { !$0.hits.isEmpty }
    }
    let q = SearchQuery.parse(raw)
    let ids = q.terms.filter { $0.key == "id" && !$0.negated }.flatMap(\.values)
    let filtered = q.terms.contains { $0.key != "id" } // a filter only tickets answer
    let words = q.words
    func has(_ hay: String) -> Bool { !words.isEmpty && words.allSatisfy { SearchQuery.normalize(hay).contains($0) } }

    let acts = filtered || !ids.isEmpty ? [] : actions.filter { has($0.title + " " + $0.detail) }

    let tickets = rank(topics.filter(q.shows), words: words).prefix(limit).map(hit)

    let byAgent = agents.filter { a in
      if filtered { return false }
      if !ids.isEmpty { return a.topicId.map { ids.contains(String($0)) } == true && (words.isEmpty || has(hay(a))) }
      return has(hay(a))
    }
    .sorted { ($0.live ? 0 : 1, -$0.id) < ($1.live ? 0 : 1, -$1.id) }
    .prefix(limit)
    .map { a in
      Hit(id: "agent:\(a.id)", target: .agent(a.id), title: a.name,
          detail: a.topicId.map { id in "#\(id)" + (topics.first { $0.id == id }.map { "  " + $0.bareTitle } ?? "") } ?? "",
          kind: [kindLabel(a.kind), a.state].filter { !$0.isEmpty }.joined(separator: " · "), symbol: a.kind == "assistant" ? "bubble.left.and.bubble.right" : a.topicId == nil ? "point.3.connected.trianglepath.dotted" : "terminal")
    }

    let prs = prHits(q, ids: ids, topics: topics)

    let places = filtered || !ids.isEmpty ? [] : spaces.filter { has($0.title + " " + $0.words) }
    let tuned = filtered || !ids.isEmpty ? [] : settings.filter { has($0.title + " " + $0.words) }
    func hits(_ list: [Place], _ kind: String) -> [Hit] {
      list.map { Hit(id: "\($0.target)", target: $0.target, title: $0.title, detail: $0.detail, kind: kind, symbol: $0.symbol) }
    }
    return [
      Group(title: "Actions", hits: acts),
      Group(title: "Tickets", hits: Array(tickets)),
      Group(title: "Agents et pilotes", hits: Array(byAgent)),
      Group(title: "PR", hits: prs),
      Group(title: "Espaces", hits: hits(places, "Espace")),
      Group(title: "Réglages", hits: hits(tuned, "Réglage")),
    ].filter { !$0.hits.isEmpty }
  }

  static func hay(_ a: AgentEntry) -> String { "\(a.name) \(kindLabel(a.kind)) \(a.kind) " + (a.topicId.map { "#\($0)" } ?? "") }

  static func kindLabel(_ k: String) -> String {
    switch k { case "chat": "libre"; case "tickets": "brouillon"; case "assistant": "Crew"; default: k }
  }

  // Tickets the search shows, in the panel's order (its sections), the ones whose title starts with the words first.
  public static func rank(_ topics: [Topic], words: [String]) -> [Topic] {
    func fit(_ t: Topic) -> Int {
      guard !words.isEmpty else { return 0 }
      let title = SearchQuery.normalize(t.bareTitle)
      if title.hasPrefix(words.joined(separator: " ")) { return 0 }
      let starts = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
      return words.allSatisfy { w in starts.contains { $0.hasPrefix(w) } } ? 1 : 2
    }
    return SearchQuery.ordered(topics).enumerated()
      .sorted { (fit($0.element), $0.offset) < (fit($1.element), $1.offset) }
      .map(\.element)
  }

  static func hit(_ t: Topic) -> Hit {
    let label = SearchQuery.sectionOrder.first { $0.0 == t.section }?.1 ?? ""
    let detail = ["#\(t.id)", t.notionStatus, t.tag ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    return Hit(id: "ticket:\(t.id)", target: .ticket(t.id), title: t.bareTitle, detail: detail,
               kind: t.closed ? (t.state == "done" ? "Terminé" : "Ignoré") : label, symbol: "doc.text")
  }

  // A PR by its number (#23614, pr:23614 or the bare number): the ticket that holds it opens.
  static func prHits(_ q: SearchQuery, ids: [String], topics: [Topic]) -> [Hit] {
    let numbers = q.terms.filter { $0.key == "pr" && !$0.negated }.flatMap(\.values) + q.words.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
    let wanted = numbers.filter { $0.count >= 2 && Int($0) != nil }
    func named(_ pr: PR) -> Bool {
      let n = String(pr.number)
      return wanted.contains { n.hasPrefix($0) } || ids.contains { n == $0 || ($0.count >= 4 && n.hasPrefix($0)) }
    }
    var out: [Hit] = []
    for t in SearchQuery.ordered(topics) {
      for pr in t.prs where named(pr) && !out.contains(where: { $0.id == "pr:\(pr.number)" }) {
        out.append(Hit(id: "pr:\(pr.number)", target: .ticket(t.id), title: "PR #\(pr.number)", detail: "#\(t.id)  \(t.bareTitle)",
                       kind: pr.stateLabel ?? "", symbol: "arrow.triangle.branch"))
      }
    }
    return Array(out.prefix(limit))
  }

  // Where the query's words sit in a text, accents and case aside: what the row draws in bold.
  public static func marks(_ text: String, query: String) -> [Range<String.Index>] {
    let q = SearchQuery.parse(query)
    let needles = q.words.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
      + q.terms.filter { ["id", "pr"].contains($0.key) && !$0.negated }.flatMap(\.values).filter { Int($0) != nil }
    var out: [Range<String.Index>] = []
    for n in needles where !n.isEmpty {
      var from = text.startIndex
      while from < text.endIndex, let r = text.range(of: n, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
        if !out.contains(where: { $0.overlaps(r) }) { out.append(r) }
        from = r.upperBound
      }
    }
    return out.sorted { $0.lowerBound < $1.lowerBound }
  }
}

extension SearchQuery {
  // The panel's sections, in its order: its list and the palette's tickets.
  public static let sectionOrder: [(String, String)] = [
    ("you", "À toi"), ("todo", "À faire"), ("doing", "En cours"), ("later", "Plus tard"), ("done", "Terminé"), ("ignored", "Ignoré"),
  ]

  // A ticket the search shows: a match, and closed only when the search could be looking for one.
  public func shows(_ t: Topic) -> Bool { (!t.closed || wantsClosed) && matches(t) }

  // The panel's order: by section, then as the feed lists them.
  public static func ordered(_ topics: [Topic]) -> [Topic] {
    sectionOrder.flatMap { key, _ in topics.filter { $0.section == key } }
  }
}
