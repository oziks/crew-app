import Foundation

// A ticket's « Dernière action »: the latest thing that happened on it, wherever it came from (a Notion event and who
// made it, a PR's last change, its agent's state), in one line; new when it came after the user last read the ticket.
// Pure, so `checks` tests it.
public struct LastAction: Equatable, Sendable {
  public enum Source: String, Sendable { case notion, pr, agent, crew }
  public var date: Date
  public var source: Source
  public var tone: String // what the mark shows: notion, comment, mention, status, assigned, reminder, merged, red, green, review, agent, asks, failed, working
  public var text: String
  public var new: Bool
  public var more: Int // other news since the last read, beside this one

  public static func of(_ t: Topic, agents: [EngineAgent] = [], now: Date = Date()) -> LastAction? {
    var all: [(Date, Source, String, String)] = []
    for e in t.entries { if let d = e.date, let line = notionLine(e) { all.append((d, e.kind == "reminder" ? .crew : .notion, line.tone, line.text)) } }
    for pr in t.prs { if let ev = pr.event, let d = pr.eventAt.flatMap(Clock.parse), let line = prLine(ev, pr.number) { all.append((d, .pr, line.tone, line.text)) } }
    for a in agents where a.topicId == t.id {
      if let d = a.statusAt.flatMap(Clock.parse), let line = agentLine(a) { all.append((d, .agent, line.tone, line.text)) }
    }
    guard let last = all.max(by: { $0.0 < $1.0 }) else { return nil }
    let seen = t.seenAt.flatMap(Clock.parse)
    let fresh = all.filter { seen == nil || $0.0 > seen! }
    let new = seen.map { last.0 > $0 } ?? t.unread
    return LastAction(date: last.0, source: last.1, tone: last.2, text: last.3, new: new, more: new ? max(0, fresh.count - 1) : 0)
  }

  static func clip(_ s: String, _ n: Int = 90) -> String {
    let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return one.count > n ? String(one.prefix(n - 1)) + "…" : one
  }

  public static func notionLine(_ e: Entry) -> (tone: String, text: String)? {
    let who = e.who
    switch e.kind {
    case "status":
      // "Statut de ton ticket, Status : A → B" → "A → B"
      let change = e.detail.components(separatedBy: " : ").last ?? e.detail
      return ("status", who.map { tr("%@ · Statut %@", $0, change) } ?? tr("Statut %@", change))
    case "comment":
      return ("comment", who.map { tr("%@ a commenté : %@", $0, clip(e.body ?? "", 70)) } ?? tr("Commentaire : %@", clip(e.body ?? e.detail, 70)))
    case "mention":
      return ("mention", who.map { tr("%@ t’a mentionné : %@", $0, clip(e.body ?? "", 70)) } ?? tr("Mentionné : %@", clip(e.body ?? e.detail, 70)))
    case "assigned":
      return ("assigned", who.map { "\(e.headline) · \(tr("par %@", $0))" } ?? e.headline)
    case "new_ticket":
      return ("notion", who.map { tr("Nouveau ticket de %@", $0) } ?? e.headline)
    case "reminder":
      return ("reminder", clip(e.detail))
    case "", "manual": return nil
    default:
      return ("notion", clip(e.headline))
    }
  }

  public static func prLine(_ ev: String, _ n: Int) -> (tone: String, text: String)? {
    if ev.hasPrefix("feedback:") { return ("review", tr("%@ a commenté la PR #%d", String(ev.dropFirst(9)), n)) }
    switch ev {
    case "merged": return ("merged", tr("PR #%d mergée", n))
    case "closed": return ("notion", tr("PR #%d fermée", n))
    case "ready": return ("review", tr("PR #%d prête à relire", n))
    case "opened": return ("review", tr("PR #%d ouverte", n))
    case "approved": return ("merged", tr("PR #%d approuvée", n))
    case "changes": return ("red", tr("Changements demandés sur #%d", n))
    case "ci_red": return ("red", tr("CI rouge sur #%d", n))
    case "ci_green": return ("green", tr("CI verte sur #%d", n))
    default: return nil
    }
  }

  public static func agentLine(_ a: EngineAgent) -> (tone: String, text: String)? {
    // "input" is also an agent whose turn ended: only an open request, or its Suite line asking, waits on the user.
    let suite = a.suite.map { clip($0.trimmingCharacters(in: CharacterSet(charactersIn: "-\u{2013}• ")), 70) }
    if a.status == "input", !a.pending.isEmpty { return ("asks", tr("L’agent attend ton accord")) }
    if a.status == "input" || a.status == "idle", let suite, BallRules.asks(a.suite ?? "") { return ("asks", tr("L’agent attend ta réponse · %@", suite)) }
    switch a.status {
    case "failed": return ("failed", tr("L’agent a échoué"))
    case "working", "preparing": return ("working", tr("L’agent travaille"))
    case "ended": return nil
    default: return ("agent", suite.map { tr("L’agent a fini · %@", $0) } ?? tr("L’agent a fini"))
    }
  }
}
