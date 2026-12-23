import Foundation

// Inbox IDE 2's left rail: the scopes of the user's work, each a list of its own. Pure, so `checks` tests it.
public enum Scope: String, CaseIterable, Identifiable, Sendable {
  case waiting, later, new, doing, todo, prs, pilots, drafts

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .waiting: return tr("À moi")
    case .later: return tr("Plus tard")
    case .new: return tr("Non lus")
    case .doing: return tr("En cours")
    case .todo: return tr("À faire")
    case .prs: return "PR"
    case .pilots: return tr("Pilotes")
    case .drafts: return tr("Brouillons")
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
public enum WaitReason: Int, CaseIterable, Comparable, Sendable {
  case request, proposal, failed, reminder, finished, ciRed, merged

  public static func < (a: WaitReason, b: WaitReason) -> Bool { a.rawValue < b.rawValue }

  // The board's reason it stands for: its group is that reason's plural, one vocabulary for both.
  public var why: BallWhy {
    switch self {
    case .request: return .request
    case .proposal: return .proposal
    case .failed: return .failed
    case .reminder: return .reminder
    case .finished: return .finished
    case .ciRed: return .ciRed
    case .merged: return .merged
    }
  }

  public var group: String { why.plural }
}

// Who holds the ball on a ticket: the one rule every surface reads (board, rail, panel, menu bar). Only À moi asks
// the user for something; every card elsewhere has a date or a signal that brings it back to À moi. Derived, never
// stored: no ticket changes state because of it.
public enum Ball: Int, CaseIterable, Comparable, Sendable {
  case me, waiting, agent, ship, later

  public static func < (a: Ball, b: Ball) -> Bool { a.rawValue < b.rawValue }

  public var title: String {
    switch self {
    case .me: return tr("À moi")
    case .waiting: return BallWhy.waitingOn.label
    case .agent: return BallWhy.working.label
    case .ship: return tr("À merger / en prod")
    case .later: return tr("Plus tard")
    }
  }
}

// Why a ticket sits in its column, most urgent first within the column.
public enum BallWhy: Int, CaseIterable, Comparable, Sendable {
  // À moi
  case request, proposal, question, failed, ciRed, followUp, reminder, notion, closedPR, finished, draft, idle
  // elsewhere
  case waitingOn, review, working, toMerge, merged, prod, dated, someday

  public static func < (a: BallWhy, b: BallWhy) -> Bool { a.rawValue < b.rawValue }

  // A row's section on the board (singular) and the same reason as a filter or a group (plural): one source for both,
  // so a section and its filter never name one thing two ways.
  public var label: String {
    switch self {
    case .request: return tr("Autorisation à donner")
    case .proposal: return tr("Proposition à valider")
    case .question: return tr("Question pour toi")
    case .failed: return tr("Agent en erreur")
    case .ciRed: return tr("CI rouge")
    case .followUp: return tr("À relancer")
    case .reminder: return tr("Rappel")
    case .notion: return tr("Nouveau dans Notion")
    case .closedPR: return tr("PR ouverte sur un ticket clos")
    case .finished: return tr("Agent a fini")
    case .draft: return tr("PR en brouillon")
    case .idle: return tr("En cours, rien ne bouge")
    case .waitingOn: return tr("En attente de quelqu’un")
    case .review: return tr("En revue")
    case .working: return tr("Agent en cours")
    case .toMerge: return tr("Approuvée, à merger")
    case .merged: return tr("Mergée, à clore")
    case .prod: return tr("Attend la prod")
    case .dated: return tr("À une date")
    case .someday: return tr("À démarrer")
    }
  }

  public var plural: String {
    switch self {
    case .request: return tr("Autorisations")
    case .proposal: return tr("Propositions")
    case .question: return tr("Questions")
    case .failed: return tr("Agents en erreur")
    case .ciRed: return tr("CI rouge")
    case .followUp: return tr("À relancer")
    case .reminder: return tr("Rappels")
    case .notion: return tr("Nouveaux dans Notion")
    case .closedPR: return tr("PR ouvertes sur un ticket clos")
    case .finished: return tr("Agents ayant fini")
    case .draft: return tr("PR en brouillon")
    case .idle: return tr("En cours, rien ne bouge")
    case .waitingOn: return tr("En attente de quelqu’un")
    case .review: return tr("En revue")
    case .working: return tr("Agents en cours")
    case .toMerge: return tr("Approuvées, à merger")
    case .merged: return tr("Mergées, à clore")
    case .prod: return tr("Attendent la prod")
    case .dated: return tr("À une date")
    case .someday: return tr("À démarrer")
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
      return asker(t, agents: agents)?.suite.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-\u{2013}• ")) } ?? ""
    case .followUp: return (r?.text).map { $0.isEmpty ? tr("À relancer") : tr("Relancer %@ ?", $0) } ?? tr("À relancer")
    case .reminder: return r.map { $0.text.isEmpty ? $0.when(now: now) : $0.text } ?? ""
    case .waitingOn: return [r?.text, r.map { tr("relance %@", $0.when(now: now)) }].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    case .prod: return r.map { $0.text.isEmpty ? tr("En prod") : tr("En prod : %@", $0.text) } ?? tr("En prod")
    case .dated: return (r.map { $0.when(now: now) } ?? "") + (r.map { $0.text.isEmpty ? "" : " · " + $0.text } ?? "")
    case .working: // where it stands in its own words; the column already says it works
      return agents.filter { $0.topicId == t.id && ["working", "preparing"].contains($0.status) }.compactMap(\.suite).first ?? ""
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
    // Its section already says why (Autorisation à donner, Rappel…): the line says only what is new.
    case .request: return agent?.suite ?? tr("%d en attente", waiting(agent))
    case .proposal: // the card in front of the agent's dock: its oldest (the engine lists the newest first)
      return agent?.openProposals.last?.headline ?? tr("%d en attente", waiting(agent))
    case .failed: return tr("Relance-le depuis son onglet")
    case .reminder:
      guard let r = t.reminder else { return "" }
      if r.kind == "prod" { return r.text.isEmpty ? tr("En prod") : tr("En prod · %@", r.text) }
      return r.text.isEmpty ? r.when() : r.text
    case .finished: return agent?.suite ?? tr("Tour terminé : à relire")
    case .ciRed: return pr.map { tr("PR #%d · checks en échec", $0.number) } ?? tr("Checks en échec")
    case .merged:
      let merged = pr.map { tr("PR #%d mergée", $0.number) } ?? tr("PR mergée")
      return t.notionStatus.isEmpty ? merged : tr("%@ · Notion « %@ »", merged, t.notionStatus)
    case nil:
      if t.snoozed, let r = t.reminder { return r.text.isEmpty ? tr("Rappel %@", r.when()) : tr("Rappel %@ · %@", r.when(), r.text) }
      if let s = agent?.suite { return s }
      if let pr { return tr("PR #%d · %@", pr.number, prState(pr)) }
      return t.notionStatus
    }
  }

  public static func prState(_ pr: PR) -> String {
    if pr.state == "merged" { return tr("mergée") }
    if pr.state == "closed" { return tr("fermée") }
    if pr.draft == true { return tr("brouillon") }
    switch pr.checks {
    case "fail": return tr("checks ✗")
    case "pending": return tr("checks en cours")
    case "pass": return pr.review == "approved" ? tr("checks ✓ · approuvée") : tr("checks ✓")
    default: return tr("ouverte")
    }
  }
}
