import Foundation

// The assistant's page opens on the user's day, computed from what the inbox knows (no model, so instant and never
// missing a ticket): what waits on them first, then what unblocks others, then the reminders still due today. The same
// rules as T'attend and Plus tard, so they never disagree. Pure, so `checks` tests it.
public struct DailyBrief: Sendable {
  public struct Item: Sendable, Identifiable {
    public var topic: Topic
    public var line: String
    public var id: Int { topic.id }
  }
  public struct Section: Sendable, Identifiable {
    public var title: String
    public var items: [Item]
    public var id: String { title }
  }

  public var sections: [Section]
  public var count: Int { sections.reduce(0) { $0 + $1.items.count } }

  public static func make(topics: [Topic], agents: [EngineAgent], seen: [Int: Int], now: Date = Date(), calendar: Calendar = .current) -> DailyBrief {
    let open = topics.filter { !$0.closed }
    var waiting: [(WaitReason, Item)] = []
    var used = Set<Int>()
    for t in open {
      guard let (r, a) = ScopeRules.reason(t, agents: agents, seen: seen) else { continue }
      waiting.append((r, Item(topic: t, line: ScopeRules.line(t, reason: r, agent: a))))
      used.insert(t.id)
    }
    let blocked = waiting.filter { [.request, .failed].contains($0.0) }.map(\.1)
    let unblock = waiting.filter { [.ciRed, .merged].contains($0.0) }.map(\.1)
      + open.filter { !used.contains($0.id) && ScopeRules.prGroup($0) == "Prêtes à merger" }
        .compactMap { t in Self.ready(t).map { Item(topic: t, line: tr("PR #%d prête à merger", $0.number)) } }
    let back = waiting.filter { [.reminder, .finished].contains($0.0) }.map(\.1)
    let today = open.filter {
      guard $0.snoozed, let r = $0.reminder, r.kind == "date", let d = r.due else { return false }
      return calendar.isDate(d, inSameDayAs: now)
    }
    .sorted { ($0.reminder?.due ?? now) < ($1.reminder?.due ?? now) }
    .map { Item(topic: $0, line: ScopeRules.line($0, reason: nil, agent: nil)) }
    let sections = [
      Section(title: tr("T’attend"), items: blocked),
      Section(title: tr("Débloque la suite"), items: unblock),
      Section(title: tr("Revenu vers toi"), items: back),
      Section(title: tr("Rappels aujourd’hui"), items: today),
    ]
    return DailyBrief(sections: sections.filter { !$0.items.isEmpty })
  }

  // The PR that makes a ticket ready to merge (the one prGroup saw), never just its last one: a closed draft listed
  // after it would be named instead.
  public static func ready(_ t: Topic) -> PR? {
    t.prs.first { ($0.state == "open" || $0.state == nil) && $0.draft != true && $0.checks == "pass" && $0.review == "approved" }
  }

  // Given to the assistant with the user's first message: it starts from what they see.
  public var text: String {
    if sections.isEmpty { return "Rien ne t’attend aujourd’hui." }
    return sections.map { s in
      "\(s.title) :\n" + s.items.map { "- #\($0.topic.id) \($0.topic.bareTitle) : \($0.line)" }.joined(separator: "\n")
    }.joined(separator: "\n")
  }
}
