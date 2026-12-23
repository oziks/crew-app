import Foundation

// What Crew's engine (engine/server.mjs) sends: its agents and their events, folded into a transcript to show.

public enum JSONValue: Decodable, Equatable, Sendable {
  case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let b = try? c.decode(Bool.self) { self = .bool(b) }
    else if let n = try? c.decode(Double.self) { self = .number(n) }
    else if let s = try? c.decode(String.self) { self = .string(s) }
    else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
    else { self = .object(try c.decode([String: JSONValue].self)) }
  }

  public subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] } else { return nil } }
  public var string: String? { if case .string(let s) = self { return s } else { return nil } }
  public var number: Double? { if case .number(let n) = self { return n } else { return nil } }
  public var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
  public var array: [JSONValue] { if case .array(let a) = self { return a } else { return [] } }

  // Back to plain Foundation values, to send an edited tool input back as JSON.
  public var any: Any {
    switch self {
    case .string(let s): return s
    case .number(let n): return n
    case .bool(let b): return b
    case .object(let o): return o.mapValues(\.any)
    case .array(let a): return a.map(\.any)
    case .null: return NSNull()
    }
  }
}

public struct EngineAgent: Decodable, Identifiable, Equatable, Sendable {
  public var id: Int
  public var topicId: Int? // none: a pilot or a tickets agent
  public var kind: String
  public var status: String
  public var startedAt: String
  public var startedDate: Date? {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: startedAt) ?? ISO8601DateFormatter().date(from: startedAt)
  }
  public var statusAt: String?
  public var cwd: String?
  public var title: String?
  public var label: String? // the user's first own message to it, its default name
  public var lastSeq: Int
  public var lastAt: String? // its latest event: a conversation's last activity
  public var contextTokens: Int? // a conversation's context, in tokens: its last turn's, else a guess
  public var titleBy: String? // a conversation's title: "user" (the user's) or "crew" (its own)
  public var lastDate: Date? {
    guard let lastAt else { return nil }
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: lastAt) ?? ISO8601DateFormatter().date(from: lastAt)
  }
  public var suite: String? // the "Suite" line of its last message's status block: where it stands, in its words
  public var turn: AgentTurn? // its last message's Fait / En cours / Suite, when it ends with them
  public var pending: [String]
  public var pendingSince: String? // when its oldest open request was asked
  public var proposals: [OpenProposal]? // its cards the user has not answered, newest first
  public var openProposals: [OpenProposal] { proposals ?? [] }
  public var activity: AgentActivity?
  public var parentId: Int? // its pilot, when it works through a queue
  public var parentName: String?
  public var pilot: PilotInfo? // a pilot's settings and progress
}

public struct OpenProposal: Decodable, Equatable, Sendable, Identifiable {
  public var id: String
  public var reason: String?
  public var actions: [ProposedAction]?
  public var at: String?
  // What it would do, else why it was put.
  public var headline: String? { ProposedAction.headline(actions ?? []) ?? reason }
}

// A pilot (engine kind "pilot"): an agent working through a queue of tickets with one child agent each.
public struct PilotInfo: Decodable, Equatable, Sendable {
  public var name: String
  public var query: String?
  public var parallel: Int
  public var paused: Bool
  public var total: Int
  public var done: Int
}

// One ticket of a pilot's queue: todo, started (its child at work or done with its turn), handled or skipped.
public struct PilotItem: Decodable, Equatable, Sendable, Identifiable {
  public var topicId: Int
  public var pos: Int
  public var state: String
  public var childId: Int?
  public var note: String?
  public var title: String?
  public var childStatus: String?
  public var childKind: String?
  public var waiting: Bool
  public var wave: Int? // the pilot's plan: its wave, the code it touches, the ticket it builds on
  public var area: [String]
  public var afterTopic: Int?
  public var id: Int { topicId }

  enum CodingKeys: String, CodingKey { case topicId, pos, state, childId, note, title, childStatus, childKind, waiting, wave, area, afterTopic }

  // Plan fields may be missing (an engine from before plans): no wave, no area.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    topicId = try c.decode(Int.self, forKey: .topicId)
    pos = try c.decodeIfPresent(Int.self, forKey: .pos) ?? 0
    state = try c.decode(String.self, forKey: .state)
    childId = try c.decodeIfPresent(Int.self, forKey: .childId)
    note = try c.decodeIfPresent(String.self, forKey: .note)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    childStatus = try c.decodeIfPresent(String.self, forKey: .childStatus)
    childKind = try c.decodeIfPresent(String.self, forKey: .childKind)
    waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
    wave = try c.decodeIfPresent(Int.self, forKey: .wave)
    area = try c.decodeIfPresent([String].self, forKey: .area) ?? []
    afterTopic = try c.decodeIfPresent(Int.self, forKey: .afterTopic)
  }

  // Its area in a word: the last part of its first path, and how many more.
  public var zone: String? {
    guard let first = area.first else { return nil }
    let name = first.split(separator: "/").last.map(String.init) ?? first
    return area.count > 1 ? "\(name) +\(area.count - 1)" : name
  }

  public init(topicId: Int, pos: Int = 0, state: String = "todo", childId: Int? = nil, note: String? = nil, title: String? = nil,
              childStatus: String? = nil, waiting: Bool = false, wave: Int? = nil, area: [String] = [], afterTopic: Int? = nil) {
    (self.topicId, self.pos, self.state, self.childId, self.note, self.title) = (topicId, pos, state, childId, note, title)
    (self.childStatus, self.childKind, self.waiting) = (childStatus, nil, waiting)
    (self.wave, self.area, self.afterTopic) = (wave, area, afterTopic)
  }

  // Where the ticket stands, in the queue's words.
  public var phase: Phase {
    switch state {
    case "handled": return .handled
    case "skipped": return .skipped
    case "started":
      if waiting || childStatus == "failed" { return .waiting }
      return childStatus == "working" ? .working : .reported
    default: return .todo
    }
  }
  public enum Phase: Equatable, Sendable { case todo, working, waiting, reported, handled, skipped }
}

public struct PilotQueue: Decodable, Equatable, Sendable {
  public var name: String
  public var parallel: Int
  public var paused: Bool
  public var total: Int
  public var done: Int
  public var items: [PilotItem]

  public init(name: String, parallel: Int, paused: Bool, total: Int, done: Int, items: [PilotItem]) {
    (self.name, self.parallel, self.paused, self.total, self.done, self.items) = (name, parallel, paused, total, done, items)
  }

  // The queue by wave, in order; tickets not planned yet last.
  public var waves: [(wave: Int?, items: [PilotItem])] {
    let keys = Array(Set(items.map(\.wave))).sorted { ($0 ?? .max) < ($1 ?? .max) }
    return keys.map { k in (k, items.filter { $0.wave == k }) }
  }
}

public struct EngineEvent: Decodable, Equatable, Sendable {
  public var agentId: Int
  public var seq: Int
  public var type: String
  public var data: JSONValue
  public var at: String

  public init(agentId: Int, seq: Int, type: String, data: JSONValue, at: String = "") {
    (self.agentId, self.seq, self.type, self.data, self.at) = (agentId, seq, type, data, at)
  }

  public static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
  }()
}

public struct Question: Equatable, Sendable {
  public struct Option: Equatable, Sendable { public var label: String; public var description: String }
  public var question: String
  public var header: String
  public var options: [Option]
  public var multiSelect: Bool
}

public enum ToolState: Equatable, Sendable { case running, ok, failed }

// One action of an assistant's card: a ticket, what to do (todo, doing, done, ignored, remind, unremind, analyse) and,
// for a reminder, when (prod or an ISO date) and what then.
public struct ProposedAction: Equatable, Sendable, Identifiable, Decodable {
  public var topicId: Int
  public var title: String
  public var op: String
  public var when: String?
  public var text: String?
  public var topics: [Int] // a pilot's tickets from the inbox (the card's assigned ones join them)
  public var id: String { "\(topicId)-\(op)" + (op == "assign" && topicId == 0 ? "-\(text ?? "")" : "") }

  public init(topicId: Int, title: String, op: String, when: String? = nil, text: String? = nil, topics: [Int] = []) {
    self.topicId = topicId; self.title = title; self.op = op; self.when = when; self.text = text; self.topics = topics
  }

  enum CodingKeys: String, CodingKey { case topicId, title, op, when, text, topics }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(topicId: try c.decodeIfPresent(Int.self, forKey: .topicId) ?? 0, title: try c.decodeIfPresent(String.self, forKey: .title) ?? "",
              op: try c.decode(String.self, forKey: .op), when: try c.decodeIfPresent(String.self, forKey: .when),
              text: try c.decodeIfPresent(String.self, forKey: .text), topics: try c.decodeIfPresent([Int].self, forKey: .topics) ?? [])
  }

  // A card that makes Crew itself better (a tool to build, a habit to keep), not a move on a ticket: told apart in violet.
  public var improvesCrew: Bool { op == "build" || op == "remember" }
  public var isReminder: Bool { op == "remind" || op == "unremind" }
  // A card about the agent's test browser on a real site: the user logs in themselves, or lets it act there. Blue, as a permission.
  public var isSite: Bool { op == "login" || op == "logged" || op == "autonomy" }
  // The site it is about: the engine's title, else the host of its text.
  public var host: String {
    if !title.isEmpty { return title }
    let first = (text ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
    return URL(string: first)?.host ?? first.trimmingCharacters(in: CharacterSet(charactersIn: ":,;"))
  }

  // Crew's own card moving the ticket's status in Notion (when: its role, review or next_deploy; text: the status).
  public var movesNotion: Bool { op == "notion_status" }

  // A card's kind, from its actions: Crew's own first, then a reminder, else a move on a ticket. A Notion status move
  // stays a ticket card even with the prod reminder that goes with it.
  public enum Kind: Sendable { case crew, reminder, ticket, permission
    public var label: String {
      switch self { case .crew: return tr("Pour Crew"); case .reminder: return tr("Rappel"); case .ticket: return tr("Ticket"); case .permission: return tr("Autorisation") }
    }
  }
  public static func kind(_ actions: [ProposedAction]) -> Kind {
    actions.contains { $0.improvesCrew } ? .crew : actions.contains { $0.movesNotion } ? .ticket : actions.contains { $0.isReminder } ? .reminder : actions.contains { $0.isSite } ? .permission : .ticket
  }

  // "Terminé", "Plus tard · quand c’est en prod", "Plus tard · demain 10:00".
  public func label(now: Date = Date()) -> String {
    switch op {
    case "todo": return tr("À faire")
    case "doing": return tr("En cours")
    case "done": return tr("Terminé")
    case "ignored": return tr("Ignoré")
    case "unremind": return tr("Retirer le rappel")
    case "analyse": return tr("Lancer une analyse")
    case "remember": return Self.scopeLabel(when)
    case "build": return tr("Un agent dédié s’en charge")
    case "fix": return tr("Branche, correctif, tests et PR")
    case "verify": return tr("Vérifier dans le navigateur")
    case "fixci": return tr("Corriger la CI")
    case "next": return tr("Ton agent continue")
    case "login": return tr("Me connecter")
    case "logged": return tr("C’est fait")
    case "autonomy": return tr("Autoriser sur ce site")
    case "notion_status": return "Notion · " + (text ?? "")
    case "assign": return tr("M’assigner dans Notion")
    case "pilot": return tr("Lancer un pilote")
    case "remind":
      let w = when == "prod" ? tr("quand c’est en prod") : Reminder(kind: "date", dueAt: when).when(now: now)
      return tr("Plus tard · %@", w) + ((text ?? "").isEmpty ? "" : " · " + text!)
    default: return op
    }
  }
}

extension ProposedAction {
  // The card's main button: what applying does, always a verb and its object ("Clore le ticket", "Lancer le fix"), the
  // same pattern on every card. Several moves of one kind: "Clore les 3 tickets"; a mix: "Appliquer les 2 actions".
  public static func verb(_ actions: [ProposedAction]) -> String {
    if actions.contains(where: { $0.op == "pilot" }) { return tr("Lancer le pilote") }
    guard let a = actions.first else { return tr("Appliquer") }
    if actions.count > 1 {
      guard actions.allSatisfy({ $0.op == a.op }) else { return tr("Appliquer les %d actions", actions.count) }
      let n = actions.count
      switch a.op {
      case "done": return tr("Clore les %d tickets", n)
      case "doing": return tr("Passer les %d tickets en cours", n)
      case "todo": return tr("Mettre les %d tickets à faire", n)
      case "ignored": return tr("Ignorer les %d tickets", n)
      case "assign": return tr("M’assigner les %d tickets", n)
      default: return tr("Appliquer les %d actions", n)
      }
    }
    switch a.op {
    case "done": return tr("Clore le ticket")
    case "doing": return tr("Passer le ticket en cours")
    case "todo": return tr("Mettre le ticket à faire")
    case "ignored": return tr("Ignorer le ticket")
    case "remind": return tr("Programmer le rappel")
    case "unremind": return tr("Retirer le rappel")
    case "analyse": return tr("Lancer l’analyse")
    case "build": return tr("Confier à un agent")
    case "fix": return tr("Lancer le fix")
    case "verify": return tr("Vérifier dans le navigateur")
    case "fixci": return tr("Corriger la CI")
    case "remember": return tr("Retenir la règle")
    case "next": return tr("Continuer")
    case "login": return tr("Ouvrir la connexion")
    case "logged": return tr("Confirmer la connexion")
    case "autonomy": return tr("Autoriser sur ce site")
    case "notion_status": return (a.text ?? "").isEmpty ? tr("Changer le statut") : tr("Passer en « %@ »", a.text!)
    case "assign": return tr("M’assigner le ticket")
    default: return tr("Appliquer")
    }
  }
}

extension ProposedAction {
  // What applying the card does, in one line, the effect before the why: a reminder's text,
  // "Créer « … »", "Retenir « … »", "#147 → Terminé". Nil for a card without actions.
  public static func headline(_ actions: [ProposedAction], title: (Int) -> String? = { _ in nil }, now: Date = Date()) -> String? {
    guard let a = actions.first else { return nil }
    let moves = ["todo", "doing", "done", "ignored"]
    // Assign then pilot: the pilot is what the user gets, on its tickets and the assigned ones.
    if let p = actions.first(where: { $0.op == "pilot" }) {
      let n = p.topics.count + actions.filter { $0.op == "assign" && ($0.topicId == 0 || !p.topics.contains($0.topicId)) }.count
      if actions.contains(where: { $0.op == "assign" }) {
        return n > 1 ? tr("M’assigner et lancer le pilote « %@ » sur %d tickets", p.title, n) : tr("M’assigner et lancer le pilote « %@ » sur %d ticket", p.title, n)
      }
      return n > 1 ? tr("Lancer le pilote « %@ » sur %d tickets", p.title, n) : tr("Lancer le pilote « %@ » sur %d ticket", p.title, n)
    }
    if actions.count > 1, actions.allSatisfy({ $0.op == "assign" }) { return tr("M’assigner %d tickets dans Notion", actions.count) }
    if actions.count > 1 {
      if actions.allSatisfy({ $0.op == a.op }), moves.contains(a.op) { return tr("%d tickets → %@", actions.count, a.label(now: now)) }
      return (headline([a], title: title, now: now) ?? "") + " (+\(actions.count - 1))"
    }
    let t = title(a.topicId) ?? a.title
    let named = t.isEmpty ? "#\(a.topicId)" : "#\(a.topicId) \(t)"
    let text = (a.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    switch a.op {
    case "remind": // what to do then; its mark says it is a reminder, its detail says when
      if !text.isEmpty { return text }
      return tr("Rappel %@", a.when == "prod" ? tr("quand c’est en prod") : Reminder(kind: "date", dueAt: a.when).when(now: now))
    case "unremind": return tr("Retirer le rappel de #%d", a.topicId)
    case "build": return tr("Confier à un agent : « %@ »", a.title)
    case "fix": return tr("Lancer le fix sur %@", named)
    case "verify": // its short name, else the scenario's first step
      let name = a.title.isEmpty ? String(text.split(separator: "\n").first ?? "") : a.title
      return tr("Vérifier « %@ » dans le navigateur", name)
    case "fixci": // the failing test and its cause, first line
      let first = String(text.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
      return first.isEmpty ? tr("Corriger la CI") : tr("Corriger la CI : %@", first)
    case "remember": return tr("Retenir « %@ »", text)
    case "next": return text.isEmpty ? a.title : text // the agent's Suite, in its words
    case "login": return tr("Connexion requise sur %@", a.host)
    case "logged": return tr("Connecte-toi dans la fenêtre Chrome, puis confirme la connexion")
    case "autonomy": return tr("Agir en autonomie sur %@ ?", a.host)
    case "analyse": return tr("Analyser %@", named)
    case "notion_status": return named + " → " + text // the status, as Notion names it
    case "assign": return tr("M’assigner %@ dans Notion", named)
    default: return moves.contains(a.op) ? named + " → " + a.label(now: now) : a.op
    }
  }

  // Who an instruction kept goes to: "agent:fix" → "Pour tes agents fix".
  public static func scopeLabel(_ scope: String?) -> String {
    guard let s = scope, s.hasPrefix("agent:") else { return tr("Pour tous tes agents") }
    let kind = String(s.dropFirst(6))
    return kind == "chat" ? tr("Pour tes agents de discussion") : tr("Pour tes agents %@", kind)
  }
}

public struct TicketGroup: Equatable, Sendable, Identifiable {
  public struct Entry: Equatable, Sendable, Identifiable {
    public var topicId: Int
    public var note: String
    public var id: Int { topicId }
    public init(topicId: Int, note: String) { self.topicId = topicId; self.note = note }
  }
  public var title: String
  public var items: [Entry]
  public var id: String { title + items.map { String($0.topicId) }.joined(separator: ",") }
  public init(title: String, items: [Entry]) { self.title = title; self.items = items }
}

public enum TranscriptItem: Identifiable, Equatable, Sendable {
  case user(seq: Int, text: String)
  case text(seq: Int, text: String)
  case tool(seq: Int, id: String, name: String, summary: String, state: ToolState, output: String)
  // A held tool call; resolved is nil while it waits, then whether the user allowed it.
  case permission(seq: Int, request: String, tool: String, summary: String, input: JSONValue, resolved: Bool?)
  case question(seq: Int, request: String, questions: [Question], input: JSONValue, resolved: Bool?)
  case result(seq: Int, ok: Bool, turns: Int?, seconds: Double?)
  case failure(seq: Int, message: String)
  case note(seq: Int, text: String)
  // What a pilot hears from a child (its report), or a child from its pilot (a brief): not the user's words.
  case report(seq: Int, title: String, text: String)
  // Tickets the assistant shows, in its groups with its notes: the app draws each from its own data.
  case tickets(seq: Int, groups: [TicketGroup])
  // The assistant's card: actions it proposes, applied (true) or ignored (false) by the user, nil while it waits.
  case proposal(seq: Int, id: String, reason: String, actions: [ProposedAction], applied: Bool?)
  // Screenshots from the agent's test browser: files in its output dir, drawn under the call that took them.
  case shots(seq: Int, paths: [String])
  // A pilot the assistant's card started, once the user applied it: its link in the conversation.
  case pilotStarted(seq: Int, id: Int, name: String)

  // What a conversation shows: turns that did nothing (a restart's empty result) and a note repeating the one just
  // before are left out, they only pile up noise.
  public static func calm(_ items: [TranscriptItem]) -> [TranscriptItem] {
    var out: [TranscriptItem] = []
    for item in items {
      if case .result(_, true, let turns, _) = item, (turns ?? 0) == 0 { continue }
      if case .note(_, let text) = item, case .note(_, let last)? = out.last, last == text { continue }
      // An allowed call is already its tool row just above: the card would draw the same call twice. Refusals stay.
      if case .permission(_, _, let tool, let summary, _, true) = item,
         out.suffix(6).contains(where: { if case .tool(_, _, tool, summary, _, _) = $0 { return true }; return false }) { continue }
      out.append(item)
    }
    return out
  }

  // The assistant's conversation without its plumbing: tool searches and the calls whose result is drawn (cards) go,
  // its reads become one quiet line.
  public static func forAssistant(_ items: [TranscriptItem]) -> [TranscriptItem] {
    items.compactMap { item in
      guard case .tool(let s, _, let name, _, _, _) = item else { return item }
      switch name {
      case "mcp__assistant__inbox_overview": return .note(seq: s, text: tr("A lu l’inbox"))
      case "mcp__assistant__topic_detail": return .note(seq: s, text: tr("A lu des tickets en détail"))
      case "ToolSearch", "mcp__assistant__show_tickets", "mcp__assistant__propose_actions": return nil
      default: return item
      }
    }
  }

  // The tool calls between two messages fold into one block (a line that opens): any run with a shell command, or
  // three calls or more; one or two reads stay as their quiet rows. A failed command never hides: it breaks the run
  // and shows whole. (Shell commands used to stay in sight as in a terminal: 78 % of a conversation's height.)
  public static func blocks(_ items: [TranscriptItem], fold: Int = 3) -> [TranscriptBlock] {
    var out: [TranscriptBlock] = []
    var run: [TranscriptItem] = []
    func flush() {
      if run.count >= fold || run.contains(where: \.isCommand) { out.append(.tools(run)) } else { out += run.map { .item($0) } }
      run = []
    }
    for item in items {
      if case .tool(_, _, "Bash", _, .failed, _) = item { flush(); out.append(.item(item)) }
      else if item.isTool { run.append(item) } else { flush(); out.append(.item(item)) }
    }
    flush()
    return out
  }

  public var isCommand: Bool { if case .tool(_, _, "Bash", _, _, _) = self { return true }; return false }

  public var isTool: Bool { if case .tool = self { return true }; return false }

  // A permission or question the user has not answered yet.
  public var waiting: Bool {
    switch self {
    case .permission(_, _, _, _, _, let resolved), .question(_, _, _, _, let resolved): return resolved == nil
    default: return false
    }
  }

  public var id: Int {
    switch self {
    case .user(let s, _), .text(let s, _), .tool(let s, _, _, _, _, _), .permission(let s, _, _, _, _, _),
         .question(let s, _, _, _, _), .result(let s, _, _, _), .failure(let s, _), .note(let s, _), .report(let s, _, _),
         .proposal(let s, _, _, _, _), .tickets(let s, _), .shots(let s, _), .pilotStarted(let s, _, _): return s
    }
  }
}

public struct Transcript: Equatable, Sendable {
  public private(set) var items: [TranscriptItem] = []
  public private(set) var lastSeq = 0
  public private(set) var status = "working"
  public private(set) var model: String?
  // Why the engine held each call (policy.mjs: "écrit hors du worktree", "pousse sur le remote"…), by request.
  public private(set) var reasons: [String: String] = [:]
  // What "toujours autoriser ici" would remember, by request: only for a kind of call that can be learnt.
  public private(set) var learns: [String: String] = [:]
  // Bash calls' full command (the item's summary keeps its first line), by tool id: shown whole, like a terminal.
  public private(set) var commands: [String: String] = [:]

  public init() {}

  // The requests that wait for the user, oldest first.
  public var waiting: [TranscriptItem] {
    items.filter {
      if case .permission(_, _, _, _, _, nil) = $0 { return true }
      if case .question(_, _, _, _, nil) = $0 { return true }
      return false
    }
  }

  // Events arrive both from the history and from the live stream: each one counts once.
  public mutating func apply(_ e: EngineEvent) {
    guard e.seq > lastSeq else { return }
    lastSeq = e.seq
    let d = e.data
    switch e.type {
    case "user":
      let text = d["text"]?.string ?? ""
      // Crew's own words to the agent (a card answered, a red CI): not the user's.
      switch d["from"]?.string {
      case "pilot": items.append(.report(seq: e.seq, title: tr("Consigne du pilote"), text: text))
      case "crew": items.append(.report(seq: e.seq, title: "Crew", text: text))
      default: items.append(.user(seq: e.seq, text: text))
      }
    case "child":
      // "[Agent 12 sur #125 « … » : tour fini (input). Son dernier message :]\n…": the first line is the header.
      let text = d["text"]?.string ?? ""
      let body = text.split(separator: "\n", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
      if d["resumed"]?.bool == true {
        items.append(.note(seq: e.seq, text: tr("La file reprend")))
      } else {
        let topic = d["topic_id"]?.number.map { "#\(Int($0))" } ?? ""
        let failed = d["status"]?.string == "failed"
        items.append(.report(seq: e.seq, title: failed ? tr("%@ · agent en échec", topic) : tr("%@ · l’agent a fini son tour", topic), text: body))
      }
    case "text": items.append(.text(seq: e.seq, text: d["text"]?.string ?? ""))
    case "init": model = d["model"]?.string
    case "status": status = d["status"]?.string ?? status
    case "tool":
      let name = d["name"]?.string ?? "?"
      if name == "Bash", let id = d["id"]?.string, let cmd = d["input"]?["command"]?.string { commands[id] = cmd }
      items.append(.tool(seq: e.seq, id: d["id"]?.string ?? "", name: name, summary: Self.summary(name, d["input"]),
                         state: .running, output: ""))
    case "tool_result":
      let id = d["tool_use_id"]?.string
      let failed = d["is_error"]?.bool ?? false
      if let i = items.lastIndex(where: { if case .tool(_, id, _, _, _, _) = $0 { return true } else { return false } }),
         case .tool(let s, let tid, let name, let summary, _, _) = items[i] {
        items[i] = .tool(seq: s, id: tid, name: name, summary: summary, state: failed ? .failed : .ok, output: d["preview"]?.string ?? "")
      }
      let paths = (d["images"]?.array ?? []).compactMap(\.string)
      if !paths.isEmpty { items.append(.shots(seq: e.seq, paths: paths)) }
    case "permission":
      let tool = d["tool"]?.string ?? "?"
      let request = d["request_id"]?.string ?? ""
      let input = d["input"] ?? .null
      if let why = d["reason"]?.string { reasons[request] = why }
      if let learn = d["learn"]?.string { learns[request] = learn }
      if tool == "AskUserQuestion" {
        items.append(.question(seq: e.seq, request: request, questions: Self.questions(input), input: input, resolved: nil))
      } else {
        items.append(.permission(seq: e.seq, request: request, tool: tool, summary: Self.summary(tool, input), input: input, resolved: nil))
      }
    case "answer":
      let request = d["request_id"]?.string
      let allow = d["allow"]?.bool ?? false
      items = items.map {
        switch $0 {
        case .permission(let s, let r, let t, let sum, let i, nil) where r == request:
          return .permission(seq: s, request: r, tool: t, summary: sum, input: i, resolved: allow)
        case .question(let s, let r, let q, let i, nil) where r == request:
          return .question(seq: s, request: r, questions: q, input: i, resolved: allow)
        default: return $0
        }
      }
    case "result":
      let ms = d["duration_ms"]?.number
      items.append(.result(seq: e.seq, ok: d["subtype"]?.string == "success", turns: d["turns"]?.number.map(Int.init),
                           seconds: ms.map { $0 / 1000 }))
    case "error": items.append(.failure(seq: e.seq, message: d["message"]?.string ?? ""))
    case "adopted": items.append(.note(seq: e.seq, text: tr("Conversation reprise : la suite se passe ici")))
    case "reopened": items.append(.note(seq: e.seq, text: tr("Rouverte : la conversation reprend où elle en était")))
    case "recovered": items.append(.note(seq: e.seq, text: tr("Session précédente introuvable : Crew reprend avec un résumé de la conversation")))
    case "allowed": items.append(.note(seq: e.seq, text: tr("Autorisé par ta règle « %@ »", d["text"]?.string ?? "?")))
    case "remembered": items.append(.note(seq: e.seq, text: tr("Retenu : la prochaine fois, il ne te le demandera plus")))
    case "rules": items.append(.note(seq: e.seq, text: tr("Consignes de Crew mises à jour pour cette conversation")))
    case "notion": items.append(.note(seq: e.seq, text: tr("#%d passé en « %@ » dans Notion", Int(d["topic_id"]?.number ?? 0), d["status"]?.string ?? "?")))
    case "assigned":
      let n = Int(d["topic_id"]?.number ?? 0)
      items.append(.note(seq: e.seq, text: d["changed"]?.bool == false ? tr("Déjà assigné à #%d dans Notion", n) : tr("Assigné à #%d dans Notion", n)))
    case "pilot_started": items.append(.pilotStarted(seq: e.seq, id: Int(d["id"]?.number ?? 0), name: d["name"]?.string ?? ""))
    case "proposal":
      let actions = (d["actions"]?.array ?? []).map {
        ProposedAction(topicId: Int($0["topic_id"]?.number ?? 0), title: $0["title"]?.string ?? "", op: $0["op"]?.string ?? "",
                       when: $0["when"]?.string, text: $0["text"]?.string, topics: ($0["topics"]?.array ?? []).compactMap { $0.number.map(Int.init) })
      }
      items.append(.proposal(seq: e.seq, id: d["id"]?.string ?? "", reason: d["reason"]?.string ?? "", actions: actions, applied: nil))
    case "tickets":
      let groups = (d["groups"]?.array ?? []).map { g in
        TicketGroup(title: g["title"]?.string ?? "", items: (g["items"]?.array ?? []).map {
          TicketGroup.Entry(topicId: Int($0["topic_id"]?.number ?? 0), note: $0["note"]?.string ?? "")
        })
      }
      items.append(.tickets(seq: e.seq, groups: groups))
    case "proposal_answer":
      let id = d["proposal_id"]?.string
      items = items.map {
        if case .proposal(let s, let p, let r, let a, nil) = $0, p == id { return .proposal(seq: s, id: p, reason: r, actions: a, applied: d["applied"]?.bool ?? false) }
        return $0
      }
    case "context":
      let t = d["text"]?.string ?? ""
      items.append(.note(seq: e.seq, text: Self.isPilotBrief(t) ? tr("Pilote : il a la file et ta consigne, il propose un plan avant de lancer")
        : Self.isAssistantBrief(t) ? tr("Crew lit toute l’inbox et te propose des rangements, sans rien changer seul")
        : tr("Discussion sur le ticket : elle lit ton premier message, rien avant")))
    case "restarted":
      // The engine restarted: what was held can no longer be answered.
      items = items.map {
        switch $0 {
        case .permission(let s, let r, let t, let sum, let i, nil): return .permission(seq: s, request: r, tool: t, summary: sum, input: i, resolved: false)
        case .question(let s, let r, let q, let i, nil): return .question(seq: s, request: r, questions: q, input: i, resolved: false)
        default: return $0
        }
      }
      items.append(.note(seq: e.seq, text: tr("Le moteur a redémarré : écris-lui pour qu’il reprenne")))
    default: break
    }
  }

  // One line for a tool call: the file, the command, the pattern… rather than its whole input.
  // A pilot's tools, in words: what it did, on which tickets.
  public static func toolName(_ tool: String) -> String {
    switch tool {
    case "mcp__pilot__list_queue": return tr("Lit la file")
    case "mcp__pilot__set_plan": return tr("Planifie")
    case "mcp__pilot__start_agent": return tr("Lance un agent")
    case "mcp__pilot__agent_result": return tr("Lit le résultat")
    case "mcp__pilot__message_agent": return tr("Écrit à l’agent")
    case "mcp__pilot__mark_ticket": return tr("Marque")
    default:
      if tool.hasPrefix(Self.browser) { return Self.browserVerb(String(tool.dropFirst(Self.browser.count))) }
      if tool.hasSuffix("notion-fetch") { return tr("Lit la page Notion") }
      return tool
    }
  }

  // The agent's own test browser (Playwright MCP): each call one quiet line, a verb and what it acts on.
  public static let browser = "mcp__browser__browser_"

  // A context note's brief, told by its opener: the engine writes them in English (« You are the pilot of a queue… »,
  // « You are <name>'s assistant… »); older transcripts kept the French ones.
  static func isPilotBrief(_ t: String) -> Bool { t.hasPrefix("You are the pilot") || t.hasPrefix("Tu es le pilote") }
  static func isAssistantBrief(_ t: String) -> Bool {
    (t.hasPrefix("You are ") && t.contains("'s assistant on their inbox")) || t.hasPrefix("Tu es l'assistant") || t.hasPrefix("Tu es l’assistant")
  }
  static func browserVerb(_ action: String) -> String {
    switch action {
    case "navigate": return tr("Ouvre")
    case "navigate_back": return tr("Revient en arrière")
    case "click": return tr("Clique")
    case "type": return tr("Tape")
    case "fill_form": return tr("Remplit")
    case "press_key": return tr("Appuie sur")
    case "select_option": return tr("Choisit")
    case "hover": return tr("Survole")
    case "drag": return tr("Glisse")
    case "take_screenshot": return tr("Capture")
    case "snapshot": return tr("Lit la page")
    case "wait_for": return tr("Attend")
    case "console_messages": return tr("Lit la console")
    case "network_requests", "network_request": return tr("Lit le réseau")
    case "evaluate": return tr("Exécute du JS")
    case "tabs": return tr("Onglets")
    case "resize": return tr("Redimensionne")
    case "close": return tr("Ferme le navigateur")
    case "handle_dialog": return tr("Répond à la boîte de dialogue")
    case "file_upload": return tr("Envoie un fichier")
    default: return action.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }
  // "localhost:3000/campaigns", "« Enregistrer »" (“Enregistrer” in English), "Enter".
  static func browserSummary(_ action: String, _ input: JSONValue) -> String {
    switch action {
    case "navigate", "tabs":
      guard let raw = input["url"]?.string else { return input["action"]?.string ?? "" }
      guard let u = URL(string: raw), let host = u.host else { return raw }
      let port = u.port.map { ":\($0)" } ?? ""
      let rest = u.path == "/" ? "" : u.path
      return host + port + rest + (u.query.map { "?" + $0 } ?? "")
    case "take_screenshot": return input["element"]?.string.map(L10n.quoted) ?? (input["fullPage"]?.bool == true ? tr("page entière") : "")
    case "type": return input["text"]?.string.map(L10n.quoted) ?? ""
    case "press_key": return input["key"]?.string ?? ""
    case "fill_form":
      let n = input["fields"]?.array.count ?? 0
      return n > 1 ? tr("%d champs", n) : tr("%d champ", n)
    case "select_option": return (input["values"]?.array ?? []).compactMap(\.string).map(L10n.quoted).joined(separator: ", ")
    case "wait_for":
      if let t = input["text"]?.string { return L10n.quoted(t) }
      return input["time"]?.number.map { "\(Int($0)) s" } ?? ""
    default: return input["element"]?.string.map(L10n.quoted) ?? ""
    }
  }

  // What "Autoriser" lets the agent do, in one line: "Lancer git push …", "Modifier src/a.js".
  public static func requestHeadline(_ tool: String, _ input: JSONValue) -> String {
    let file = (input["file_path"]?.string ?? input["notebook_path"]?.string).map { ($0 as NSString).lastPathComponent }
    switch tool {
    case "Bash": return input["command"]?.string.map { tr("Lancer %@", $0.split(separator: "\n").first.map(String.init) ?? $0) } ?? tr("Lancer une commande")
    case "Edit", "MultiEdit", "NotebookEdit": return file.map { tr("Modifier %@", $0) } ?? tr("Modifier un fichier")
    case "Write": return file.map { tr("Écrire %@", $0) } ?? tr("Écrire un fichier")
    case "WebFetch": return input["url"]?.string.map { tr("Ouvrir %@", $0) } ?? tr("Ouvrir une page web")
    case "WebSearch": return tr("Chercher « %@ » sur le web", input["query"]?.string ?? "")
    case "ExitPlanMode": return tr("Approuver le plan et sortir de la lecture seule")
    case _ where tool.hasPrefix(Self.browser):
      let action = String(tool.dropFirst(Self.browser.count))
      return tr("Navigateur de test : %@", [browserVerb(action), browserSummary(action, input)].filter { !$0.isEmpty }.joined(separator: " "))
    default: return tr("Utiliser %@", tool.hasPrefix("mcp__") ? tool.split(separator: "__").dropFirst().joined(separator: " · ") : tool)
    }
  }

  public static func summary(_ tool: String, _ input: JSONValue?) -> String {
    guard let input else { return "" }
    if tool.hasPrefix(browser) { return browserSummary(String(tool.dropFirst(browser.count)), input) }
    if tool == "mcp__pilot__set_plan" {
      let items = input["items"]?.array ?? []
      let waves = Set(items.compactMap { $0["wave"]?.number }).count
      let tickets = items.count > 1 ? tr("%d tickets", items.count) : tr("%d ticket", items.count)
      return tr("%@ en %@", tickets, waves > 1 ? tr("%d vagues", waves) : tr("%d vague", waves))
    }
    if tool.hasPrefix("mcp__pilot__") {
      let ids = (input["topic_ids"]?.array ?? []).compactMap(\.number).map { "#\(Int($0))" }
        + [input["topic_id"]?.number].compactMap { $0 }.map { "#\(Int($0))" }
      let agent = input["agent_id"]?.number.map { tr("agent %d", Int($0)) }
      let state = input["state"]?.string.map { $0 == "handled" ? tr("traité") : tr("passé") }
      let words = input["instructions"]?.string ?? input["text"]?.string ?? input["note"]?.string
      return ([ids.joined(separator: " "), agent, state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        + (words.map { " · " + ($0.split(separator: "\n").first.map(String.init) ?? $0) } ?? ""))
        .trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
    }
    for key in ["command", "file_path", "notebook_path", "pattern", "url", "query", "description", "prompt"] {
      if let s = input[key]?.string, !s.isEmpty { return s.split(separator: "\n").first.map(String.init) ?? s }
    }
    if case .object(let o) = input, let first = o.keys.sorted().compactMap({ o[$0]?.string }).first { return first }
    return ""
  }

  static func questions(_ input: JSONValue) -> [Question] {
    (input["questions"]?.array ?? []).map { q in
      Question(question: q["question"]?.string ?? "", header: q["header"]?.string ?? "",
               options: (q["options"]?.array ?? []).map {
                 Question.Option(label: $0["label"]?.string ?? "", description: $0["description"]?.string ?? "")
               },
               multiSelect: q["multiSelect"]?.bool ?? false)
    }
  }

  // The tool input that answers an AskUserQuestion: the questions as asked, plus question text -> chosen labels
  // (comma-separated for a multi-select).
  public static func answering(_ input: JSONValue, _ answers: [String: String]) -> [String: Any] {
    var out = (input.any as? [String: Any]) ?? [:]
    out["answers"] = answers
    return out
  }
}

// What a working agent does now (engine activity(): live, never stored), for the spinner line under its conversation:
// thinking, writing or running a tool, since when, the tokens it wrote this turn, and its running sub-agents.
public struct AgentActivity: Decodable, Equatable, Sendable {
  public struct Subagent: Decodable, Equatable, Sendable {
    public var id: String
    public var type: String
    public var description: String
    public var tool: String?
  }
  public var state: String // thinking, writing, tool
  public var tool: String?
  public var since: String
  public var tokens: Int
  public var subagents: [Subagent]

  public init?(_ v: JSONValue) {
    guard case .object(let o) = v, let state = o["state"]?.string, let since = o["since"]?.string else { return nil }
    func int(_ x: JSONValue?) -> Int { if case .number(let n)? = x { return Int(n) }; return 0 }
    self.state = state
    self.tool = o["tool"]?.string
    self.since = since
    self.tokens = int(o["tokens"])
    if case .array(let subs)? = o["subagents"] {
      self.subagents = subs.compactMap { s in
        guard case .object(let x) = s, let id = x["id"]?.string else { return nil }
        return Subagent(id: id, type: x["type"]?.string ?? "agent", description: x["description"]?.string ?? "", tool: x["tool"]?.string)
      }
    } else { self.subagents = [] }
  }
}

// The user's Claude plan usage (engine GET /usage, what /usage shows in Claude Code).
public struct Usage: Decodable, Equatable, Sendable {
  public struct Window: Decodable, Equatable, Sendable {
    public var percent: Int
    public var resetsAt: String?
  }
  public var sevenDay: Window?
  public var fiveHour: Window?
}

// What the conversation draws: one item, or a run of tool calls folded into one line.
public enum TranscriptBlock: Identifiable, Equatable, Sendable {
  case item(TranscriptItem)
  case tools([TranscriptItem])

  public var id: Int {
    switch self {
    case .item(let i): return i.id
    case .tools(let t): return t[0].id
    }
  }

  public var isTool: Bool {
    switch self {
    case .item(let i): return i.isTool
    case .tools: return true
    }
  }
}
