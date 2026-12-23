import Foundation

// An agent's last turn's three lines, as the engine reads them (engine/suite.mjs turnSummary).
public struct AgentTurn: Decodable, Equatable, Sendable {
  public var done: String
  public var running: String
  public var next: String
  public init(done: String, running: String, next: String) { self.done = done; self.running = running; self.next = next }
}

// An agent's state, one piece of information apart from its kind (fix, analyse…): what every list says of it. Unread
// is not a state: the row's dot says it. Views compare the case, never its words.
public enum AgentState: Equatable, Sendable {
  case needsOk, question, working, preparing, finished, failed, paused, ended, open, unknown

  // seen: the last event the user has seen of it; nil when unknown (a finished turn then reads as paused).
  public static func of(_ a: EngineAgent, seen: Int? = nil) -> AgentState {
    if !a.pending.isEmpty { return .needsOk }
    if !a.openProposals.isEmpty && a.status != "working" { return .needsOk }
    if a.status == "input" {
      if BallRules.asks(a.suite) { return .question }
      return a.lastSeq > (seen ?? a.lastSeq) ? .finished : .paused
    }
    return of(status: a.status)
  }

  public static func of(status: String?) -> AgentState {
    switch status {
    case "input": return .paused
    case "failed": return .failed
    case "working": return .working
    case "preparing": return .preparing
    case "ended": return .ended
    case "open": return .open
    default: return .unknown
    }
  }

  public var label: String {
    switch self {
    case .needsOk: return tr("attend ton ok")
    case .question: return tr("question")
    case .working: return tr("travaille")
    case .preparing: return tr("prépare son espace")
    case .finished: return tr("fini")
    case .failed: return tr("en erreur")
    case .paused: return tr("en pause")
    case .ended: return tr("terminé")
    case .open: return tr("ouvert")
    case .unknown: return ""
    }
  }

  // The same word as a line's head: « Attend ton ok », « Travaille ».
  public var head: String { label.prefix(1).uppercased() + label.dropFirst() }

  // Nothing to do on it, nothing moving: drawn a step quieter.
  public var quiet: Bool { self == .paused || self == .ended || self == .unknown }
}

// An agent's kind as the user reads it: « discussion » for a free conversation, « pilote », « analyse », « fix ».
public enum AgentKind {
  public static func label(_ k: String) -> String {
    switch k {
    case "chat": return tr("discussion")
    case "pilot": return tr("pilote")
    case "analyse": return tr("analyse")
    case "tickets": return tr("brouillon")
    case "assistant": return "Crew"
    default: return k
    }
  }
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
    let said = next.map { tr("Suite : %@", $0) }
    switch status {
    case "ended": return AgentWhere(head: AgentState.ended.head, detail: turn.map { tr("Fait : %@", $0.done) }, tone: .ended)
    case "failed": return AgentWhere(head: AgentState.failed.head, detail: tr("Son tour s’est arrêté sur une erreur : relance-le ici."), tone: .failed)
    case "preparing": return AgentWhere(head: AgentState.preparing.head, detail: tr("Son worktree se crée."), tone: .working)
    default: break
    }
    if pending > 0 {
      return AgentWhere(head: AgentState.needsOk.head, detail: pending == 1 ? tr("Une autorisation à donner.") : tr("%d autorisations à donner.", pending), tone: .waits)
    }
    if status == "working" {
      return AgentWhere(head: AgentState.working.head, detail: activity ?? turn.map { tr("Avant : %@", $0.done) }, tone: .working)
    }
    if let proposal { return AgentWhere(head: AgentState.needsOk.head, detail: proposal, tone: .waits) }
    if let ciPR { return AgentWhere(head: tr("Attend la CI"), detail: tr("Crew surveille #%d et le réveille quand elle finit.", ciPR), tone: .ci) }
    return AgentWhere(head: unread ? AgentState.finished.head : AgentState.paused.head, detail: said ?? turn.map { tr("Fait : %@", $0.done) }, tone: unread ? .finished : .rest)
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
    guard let name else { return ahead > 0 ? tr("%@, sans branche", Self.commits(ahead)) : tr("Pas encore de branche") }
    if !pushed { return ahead > 0 ? tr("%@ · %@ en local", name, Self.commits(ahead)) : tr("%@ · rien de commité", name) }
    return unpushed > 0 ? tr("%@ · poussée, %@ à pousser", name, Self.commits(unpushed)) : tr("%@ · poussée", name)
  }

  static func commits(_ n: Int) -> String { n == 1 ? "1 commit" : "\(n) commits" }
}
