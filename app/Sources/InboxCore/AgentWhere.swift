import Foundation

// An agent's last turn's three lines, as the engine reads them (engine/suite.mjs turnSummary).
public struct AgentTurn: Decodable, Equatable, Sendable {
  public var done: String
  public var running: String
  public var next: String
  public init(done: String, running: String, next: String) { self.done = done; self.running = running; self.next = next }
}

// Where an agent is, in one calm line, so the user never has to type « tu en es où ? »: a state in a word or two (the
// bold head) and what it means now (the muted detail), from what the app already holds: its live status, what waits on
// the user, the CI Crew watches for it, its last turn's Fait / En cours / Suite.
public struct AgentWhere: Equatable, Sendable {
  public enum Tone: Equatable, Sendable { case waits, working, ci, finished, rest, failed, ended }

  public var head: String
  public var detail: String?
  public var tone: Tone

  public init(head: String, detail: String?, tone: Tone) { self.head = head; self.detail = detail; self.tone = tone }

  // activity: what it does this moment, in words (the spinner's line). unread: a finished turn the user has not opened.
  // ciPR: an open PR of its ticket whose checks run (Crew wakes it when they end). proposal: its newest open card.
  public static func of(status: String, pending: Int, proposal: String?, unread: Bool, activity: String?,
                        turn: AgentTurn?, suite: String?, ciPR: Int?) -> AgentWhere {
    let next = turn?.next ?? suite
    let said = next.map { "Suite : " + $0 }
    switch status {
    case "ended": return AgentWhere(head: "Terminé", detail: turn.map { "Fait : " + $0.done }, tone: .ended)
    case "failed": return AgentWhere(head: "En échec", detail: "Son tour s’est arrêté sur une erreur : relance-le ici.", tone: .failed)
    case "preparing": return AgentWhere(head: "Se prépare", detail: "Son worktree se crée.", tone: .working)
    default: break
    }
    if pending > 0 {
      return AgentWhere(head: "T’attend", detail: pending == 1 ? "Une autorisation à donner." : "\(pending) autorisations à donner.", tone: .waits)
    }
    if status == "working" {
      return AgentWhere(head: "Travaille", detail: activity ?? turn.map { "Avant : " + $0.done }, tone: .working)
    }
    if let proposal { return AgentWhere(head: "Te propose", detail: proposal, tone: .waits) }
    if let ciPR { return AgentWhere(head: "Attend la CI", detail: "Crew surveille #\(ciPR) et le réveille quand elle finit.", tone: .ci) }
    return AgentWhere(head: unread ? "A fini" : "Au repos", detail: said ?? turn.map { "Fait : " + $0.done }, tone: unread ? .finished : .rest)
  }
}

// Where a ticket's code stands before it has a PR (engine GET /topics/:id/branch).
public struct BranchState: Decodable, Equatable, Sendable {
  public var name: String?
  public var ahead: Int
  public var pushed: Bool
  public var unpushed: Int

  public init(name: String?, ahead: Int, pushed: Bool, unpushed: Int) {
    self.name = name; self.ahead = ahead; self.pushed = pushed; self.unpushed = unpushed
  }

  // The empty « Pull requests » row's second line: why there is no PR yet, in the branch's terms.
  public var noPR: String {
    guard let name else { return ahead > 0 ? "\(Self.commits(ahead)), sans branche" : "Pas encore de branche" }
    if !pushed { return ahead > 0 ? "\(name) · \(Self.commits(ahead)) en local" : "\(name) · rien de commité" }
    return unpushed > 0 ? "\(name) · poussée, \(Self.commits(unpushed)) à pousser" : "\(name) · poussée"
  }

  static func commits(_ n: Int) -> String { n == 1 ? "1 commit" : "\(n) commits" }
}
