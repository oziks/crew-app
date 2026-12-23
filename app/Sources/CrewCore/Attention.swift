import Foundation

// What the user is told: a ticket entering À moi (BallRules), once, for a reason worth a notification. A finished turn
// only, a draft PR or a ticket left in progress stay in the board without a sound. Pure, so `checks` tests it.
public enum Attention {
  public static let notifies: Set<BallWhy> = [.request, .proposal, .question, .failed, .ciRed, .followUp, .reminder, .notion, .closedPR]

  public struct Entry: Equatable, Sendable {
    public var id: Int
    public var why: BallWhy
    public var title: String
    public var line: String
    public var stamp = "" // a Notion event's or a reminder's time: a new comment on a ticket already unread is news too
    public var agentId: Int? = nil // the agent that set it off, and the moment of its conversation (the history's mark)
    public var seq: Int? = nil
    // The same ticket for another reason, or a newer event, is news again.
    public var key: String { "\(id):\(why.rawValue):\(stamp)" }
  }

  public static func entries(_ topics: [Topic], agents: [EngineAgent], seen: [Int: Int]) -> [Entry] {
    topics.compactMap { t in
      guard let b = BallRules.of(t, agents: agents, seen: seen), b.ball == .me, notifies.contains(b.why) else { return nil }
      let stamp = [.notion, .reminder, .followUp].contains(b.why) ? String(t.log.split(separator: "\n").last { $0.first?.isNumber == true }?.prefix(24) ?? "") : ""
      let mine = agents.filter { $0.topicId == t.id && $0.status != "ended" }
      let by: EngineAgent? = switch b.why {
      case .request: mine.first { !$0.pending.isEmpty }
      case .proposal: mine.first { !$0.openProposals.isEmpty }
      case .failed: mine.first { $0.status == "failed" }
      case .question: BallRules.asker(t, agents: agents)
      default: nil
      }
      return Entry(id: t.id, why: b.why, title: t.bareTitle, line: BallRules.line(t, why: b.why, agents: agents), stamp: stamp,
                   agentId: by?.id, seq: by?.lastSeq)
    }
  }

  // What is new since the keys already told; nil known (the first run ever): nothing, all of it becomes known.
  public static func news(_ now: [Entry], known: Set<String>?) -> [Entry] {
    guard let known else { return [] }
    return now.filter { !known.contains($0.key) }.sorted { ($0.why, $0.id) < ($1.why, $1.id) }
  }

  // One notification for a pass, however many came at once.
  public static func message(_ news: [Entry]) -> (title: String, body: String)? {
    guard let first = news.first else { return nil }
    if news.count == 1 { return ("#\(first.id) \(first.title)", first.line) }
    return (tr("%d choses t’attendent", news.count), news.prefix(4).map { "#\($0.id) \($0.title) · \($0.why.label)" }.joined(separator: "\n")
      + (news.count > 4 ? "\n" + tr("+ %d autres", news.count - 4) : ""))
  }
}
