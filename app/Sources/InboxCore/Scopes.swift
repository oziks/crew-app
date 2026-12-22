import Foundation

// Inbox IDE 2's left rail: the scopes of the user's work, each a list of its own. Pure, so `checks` tests it.
public enum Scope: String, CaseIterable, Identifiable, Sendable {
  case waiting, later, new, doing, todo, prs, pilots, drafts

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .waiting: return "À moi"
    case .later: return "Plus tard"
    case .new: return "Non lus"
    case .doing: return "En cours"
    case .todo: return "À faire"
    case .prs: return "PR"
    case .pilots: return "Pilotes"
    case .drafts: return "Brouillons"
    }
  }

  public var symbol: String {
    switch self {
    case .waiting: return "bubble.left.and.exclamationmark.bubble.right"
    case .later: return "clock"
    case .new: return "tray"
    case .doing: return "circle.lefthalf.filled"
    case .todo: return "circle.dashed"
    case .prs: return "arrow.triangle.branch"
    case .pilots: return "point.3.connected.trianglepath.dotted"
    case .drafts: return "square.and.pencil"
    }
  }

  // G then this letter jumps to the scope.
  public var key: Character {
    switch self {
    case .waiting: return "a"
    case .later: return "l"
    case .new: return "n"
    case .doing: return "e"
    case .todo: return "f"
    case .prs: return "r"
    case .pilots: return "p"
    case .drafts: return "b"
    }
  }

  // The rail's groups, split by a hairline.
  public static let groups: [[Scope]] = [[.waiting, .later, .new], [.doing, .todo, .prs], [.pilots, .drafts]]
}

// Why a ticket waits on the user, most urgent first.
public enum WaitReason: Int, Comparable, Sendable {
  case request, proposal, failed, reminder, finished, ciRed, merged

  public static func < (a: WaitReason, b: WaitReason) -> Bool { a.rawValue < b.rawValue }

  public var group: String {
    switch self {
    case .request: return "Demandes"
    case .proposal: return "Propositions"
    case .failed: return "En erreur"
    case .reminder: return "Rappels"
    case .finished: return "Terminés, non lus"
    case .ciRed: return "CI rouge"
    case .merged: return "Mergées, à clore"
    }
  }
}

// Who holds the ball on a ticket: the one rule every surface reads (board, rail, panel, menu bar). Only À moi asks
// the user for something; every card elsewhere has a date or a signal that brings it back to À moi. Derived, never
// stored: no ticket changes state because of it.
public enum Ball: Int, CaseIterable, Comparable, Sendable {
  case me, waiting, agent, ship, later

  public static func < (a: Ball, b: Ball) -> Bool { a.rawValue < b.rawValue }

  public var title: String {
    switch self {
    case .me: return "À moi"
    case .waiting: return "J’attends quelqu’un"
    case .agent: return "Agent bosse"
    case .ship: return "Attend prod / merge"
    case .later: return "Plus tard"
    }
  }
}

// Why a ticket sits in its column, most urgent first within the column.
public enum BallWhy: Int, Comparable, Sendable {
  // À moi
  case request, proposal, question, failed, ciRed, followUp, reminder, notion, closedPR, finished, draft, idle
  // elsewhere
  case waitingOn, review, working, toMerge, merged, prod, dated, someday

  public static func < (a: BallWhy, b: BallWhy) -> Bool { a.rawValue < b.rawValue }

  public var label: String {
    switch self {
    case .request: return "Demande d’un agent"
    case .proposal: return "Proposition d’un agent"
    case .question: return "Un agent attend ta réponse"
    case .failed: return "Agent en erreur"
    case .ciRed: return "CI rouge"
    case .followUp: return "À relancer"
    case .reminder: return "Rappel"
    case .notion: return "Nouveau dans Notion"
    case .closedPR: return "PR ouverte sur un ticket clos"
    case .finished: return "Tour d’agent non lu"
    case .draft: return "PR en brouillon"
    case .idle: return "En cours, rien ne bouge"
    case .waitingOn: return "J’attends quelqu’un"
    case .review: return "En revue"
    case .working: return "L’agent travaille"
    case .toMerge: return "Approuvée, à merger"
    case .merged: return "Mergée, à clore"
    case .prod: return "Attend la prod"
    case .dated: return "À une date"
    case .someday: return "À démarrer"
    }
  }
}

public enum BallRules {
  // nil: out of the board (a closed ticket with nothing left open).
  public static func of(_ t: Topic, agents: [EngineAgent], seen: [Int: Int]) -> (ball: Ball, why: BallWhy)? {
    let open = t.prs.filter { $0.state == "open" || $0.state == nil }
    if t.closed { return open.contains { $0.draft != true } ? (.me, .closedPR) : nil }
    // A ticket a live pilot holds goes with its pilot: one answer to the pilot moves it. Only what its own agent cannot
    // wait on stays: a request held, an error, a red CI.
    if t.heldBy != nil, let own = mine(t, agents: agents, seen: seen), ![.request, .failed, .ciRed].contains(own.why) { return nil }
    return mine(t, agents: agents, seen: seen)
  }

  // Pilots are tickets: each pilot agent speaks for its own ticket (Topic.pilot), as a fix agent does for its ticket.
  public static func attach(_ agents: [EngineAgent], to topics: [Topic]) -> [EngineAgent] {
    let ticket = Dictionary(topics.compactMap { t in t.pilot.map { ($0, t.id) } }, uniquingKeysWith: { a, _ in a })
    return agents.map { a in
      guard a.kind == "pilot", a.topicId == nil, let id = ticket[a.id] else { return a }
      var b = a; b.topicId = id; return b
    }
  }

  static func mine(_ t: Topic, agents: [EngineAgent], seen: [Int: Int]) -> (ball: Ball, why: BallWhy)? {
    let open = t.prs.filter { $0.state == "open" || $0.state == nil }
    if let (r, _) = ScopeRules.reason(t, agents: agents, seen: seen) {
      switch r {
      case .request: return (.me, .request)
      case .proposal: return (.me, .proposal)
      case .failed: return (.me, .failed)
      case .ciRed: return (.me, .ciRed)
      case .reminder: return (.me, t.reminder?.kind == "wait" ? .followUp : .reminder)
      case .finished: return (.me, agentAsks(t, agents) ? .question : .finished)
      case .merged: return (.ship, .merged)
      }
    }
    // An agent at rest whose last turn asks the user something in words, with no card: « ton go sur le plan ».
    if agentAsks(t, agents) { return (.me, .question) }
    // A Notion event the user has not read: a mention on a ticket set aside comes back too.
    if t.unread { return (.me, .notion) }
    if t.snoozed {
      switch t.reminder?.kind {
      case "wait": return (.waiting, .waitingOn)
      case "prod": return (.ship, .prod)
      default: return (.later, .dated)
      }
    }
    if ScopeRules.working(t, agents: agents) { return (.agent, .working) }
    if !open.isEmpty {
      if open.contains(where: { $0.draft != true && $0.checks == "pass" && $0.review == "approved" }) { return (.ship, .toMerge) }
      if open.allSatisfy({ $0.draft == true }) { return (.me, .draft) }
      return (.waiting, .review)
    }
    if t.state == "doing" { return (.me, .idle) }
    return (.later, .someday)
  }

  static func agentAsks(_ t: Topic, _ agents: [EngineAgent]) -> Bool { asker(t, agents: agents) != nil }

  // The agent at rest that asks the user something in its Suite line, the newest first.
  public static func asker(_ t: Topic, agents: [EngineAgent]) -> EngineAgent? {
    agents.filter { $0.topicId == t.id && $0.status == "input" && asks($0.suite) }.max { $0.lastSeq < $1.lastSeq }
  }

  // Does an agent's Suite line wait on the user? « ton go sur le plan », « ton choix entre deux options », « il me faut
  // deux décisions », « tu merges après avoir vu Robin », or a question.
  public static func asks(_ suite: String?) -> Bool {
    guard let s = suite?.lowercased().replacingOccurrences(of: "’", with: "'"), !s.isEmpty else { return false }
    if s.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return true }
    let asks = ["ton go", "ton choix", "ton avis", "ta réponse", "ta decision", "ta décision", "ton ok", "ton feu vert",
                "il me faut", "j'attends ta", "j'attends ton", "à toi de", "tu valides", "tu merges", "tu choisis", "tu préfères",
                "décisions", "décision :", "dis-moi", "dis moi", "on y va", "je lance ?"]
    return asks.contains { s.contains($0) }
  }

  // A card's second line: why it is there, in a few words, with who and when for what waits on someone.
  public static func line(_ t: Topic, why: BallWhy, agents: [EngineAgent] = [], now: Date = Date()) -> String {
    let r = t.reminder
    switch why {
    case .question: // its Suite line, without a list's leading dash
      return asker(t, agents: agents)?.suite.map { "Attend ta réponse · " + $0.trimmingCharacters(in: CharacterSet(charactersIn: "-\u{2013}• ")) } ?? why.label
    case .followUp: return (r?.text).map { $0.isEmpty ? "À relancer" : "Relancer \($0) ?" } ?? "À relancer"
    case .reminder: return "Rappel" + (r.map { $0.text.isEmpty ? "" : " : " + $0.text } ?? "")
    case .waitingOn: return [r?.text, r.map { "relance " + $0.when(now: now) }].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    case .prod: return "En prod" + (r.map { $0.text.isEmpty ? "" : " : " + $0.text } ?? "")
    case .dated: return (r.map { $0.when(now: now) } ?? "") + (r.map { $0.text.isEmpty ? "" : " · " + $0.text } ?? "")
    default: return why.label
    }
  }
}

public enum ScopeRules {
  // seen: per agent, the last event the user has seen of it (the app seeds it with every agent at its first launch). An
  // agent at rest with newer events finished a turn they have not read yet.
  public static func reason(_ t: Topic, agents: [EngineAgent], seen: [Int: Int]) -> (WaitReason, EngineAgent?)? {
    guard !t.closed else { return nil }
    let mine = agents.filter { $0.topicId == t.id && $0.status != "ended" }
    if let a = asking(mine) { return (a.pending.isEmpty ? .proposal : .request, a) }
    if let a = mine.first(where: { $0.status == "failed" }) { return (.failed, a) }
    if t.reminded { return (.reminder, nil) }
    if t.snoozed { return nil } // set aside by the user: back when its reminder is due
    if let a = mine.first(where: { $0.status == "input" && $0.lastSeq > (seen[$0.id] ?? 0) }) { return (.finished, a) }
    if t.prs.contains(where: { $0.state == "open" && $0.checks == "fail" }) { return (.ciRed, nil) }
    if !t.prs.isEmpty, t.prs.allSatisfy({ $0.state == "merged" || $0.state == "closed" }), t.prs.contains(where: { $0.state == "merged" }) {
      return (.merged, nil)
    }
    return nil
  }

  // The agent a ticket opened for a request lands on: requests first (they hold their agent), then cards; among
  // several, the one asked longest ago (an unknown time last, then the oldest agent).
  public static func asking(_ agents: [EngineAgent]) -> EngineAgent? {
    let live = agents.filter { $0.status != "ended" }
    func oldest(_ list: [EngineAgent], _ at: (EngineAgent) -> String?) -> EngineAgent? {
      list.min { a, b in
        let (x, y) = (at(a) ?? "~", at(b) ?? "~") // ISO times sort as text; "~" after any of them
        return x != y ? x < y : a.id < b.id
      }
    }
    return oldest(live.filter { !$0.pending.isEmpty }, \.pendingSince)
      ?? oldest(live.filter { !$0.openProposals.isEmpty }) { $0.openProposals.last?.at } // newest first: its oldest last
  }

  public static func working(_ t: Topic, agents: [EngineAgent]) -> Bool {
    !t.closed && agents.contains { $0.topicId == t.id && ["working", "preparing"].contains($0.status) }
  }

  public static func inScope(_ s: Scope, _ t: Topic) -> Bool {
    switch s {
    case .new: return !t.closed && !t.snoozed && (t.unread || t.section == "you")
    case .doing: return !t.closed && !t.snoozed && t.section == "doing"
    case .todo: return !t.closed && !t.snoozed && t.section == "todo"
    case .prs: return !t.closed && !t.snoozed && t.prs.contains { $0.state == "open" || $0.state == nil }
    case .later: return t.snoozed
    case .waiting, .pilots, .drafts: return false
    }
  }

  // An open PR's group in the PR scope.
  public static func prGroup(_ t: Topic) -> String {
    let open = t.prs.filter { $0.state == "open" || $0.state == nil }
    if open.contains(where: { $0.checks == "fail" }) { return "CI rouge" }
    if open.contains(where: { $0.draft != true && $0.checks == "pass" && $0.review == "approved" }) { return "Prêtes à merger" }
    if open.allSatisfy({ $0.draft == true }) { return "Brouillons" }
    return "En revue"
  }

  // What an agent holds for the user: its requests and its open cards.
  public static func waiting(_ a: EngineAgent?) -> Int { (a?.pending.count ?? 0) + (a?.openProposals.count ?? 0) }

  // The second line of a ticket's row: where it stands, in the agent's words when there is one.
  public static func line(_ t: Topic, reason: WaitReason?, agent: EngineAgent?) -> String {
    let pr = t.prs.last
    switch reason {
    case .request: return "\(waiting(agent)) en attente · Demande" + (agent?.suite.map { " · " + $0 } ?? "")
    case .proposal: // the card in front of the agent's dock: its oldest (the engine lists the newest first)
      let p = agent?.openProposals ?? []
      let front = p.last
      return "\(waiting(agent)) en attente · " + ProposedAction.kind(front?.actions ?? []).label + " : " + (front?.headline ?? "une carte")
    case .failed: return "L’agent s’est arrêté sur une erreur"
    case .reminder:
      let r = t.reminder
      return (r?.kind == "prod" ? "En prod" : "Rappel") + (r.map { $0.text.isEmpty ? "" : " · " + $0.text } ?? "")
    case .finished: return agent?.suite ?? "Tour terminé : à relire"
    case .ciRed: return pr.map { "PR #\($0.number) · checks en échec" } ?? "Checks en échec"
    case .merged:
      return (pr.map { "PR #\($0.number) mergée" } ?? "PR mergée") + (t.notionStatus.isEmpty ? "" : " · Notion « \(t.notionStatus) »")
    case nil:
      if t.snoozed, let r = t.reminder { return "Rappel \(r.when())" + (r.text.isEmpty ? "" : " · " + r.text) }
      if let s = agent?.suite { return s }
      if let pr { return "PR #\(pr.number) · " + prState(pr) }
      return t.notionStatus
    }
  }

  public static func prState(_ pr: PR) -> String {
    if pr.state == "merged" { return "mergée" }
    if pr.state == "closed" { return "fermée" }
    if pr.draft == true { return "brouillon" }
    switch pr.checks {
    case "fail": return "checks ✗"
    case "pending": return "checks en cours"
    case "pass": return pr.review == "approved" ? "checks ✓ · approuvée" : "checks ✓"
    default: return "ouverte"
    }
  }
}
