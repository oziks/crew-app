import Foundation

// The feed of `ticket-action.sh json`, and what the panel derives from it. No UI here.

public struct Feed: Decodable {
  public var pollMinutes: Int?
  public var topics: [Topic]

  public static func decode(_ data: Data) throws -> Feed {
    let dec = JSONDecoder()
    dec.keyDecodingStrategy = .convertFromSnakeCase
    return try dec.decode(Feed.self, from: data)
  }
}

public struct Agent: Decodable, Hashable {
  public var id: Int
  public var kind: String
  public var rank: Int // 5 needs input, 4 failed, 3 working, 2 tab open, 1 closed (resumable)
  public var startedAt: String?
  public var statusAt: String?
  public var label: String? // the user's first own message to it, its default name
  public var parentName: String? // the pilot that started it, when it works through a queue

  public init(id: Int, kind: String, rank: Int, startedAt: String? = nil, statusAt: String? = nil, label: String? = nil) {
    self.id = id; self.kind = kind; self.rank = rank; self.startedAt = startedAt; self.statusAt = statusAt; self.label = label
  }

  public var name: String { AgentNames.display(id, kind: kind, label: label, startedAt: startedAt) }
}

// A ticket's PR, with its status as the engine reads it from GitHub every 5 minutes (engine/prs.mjs) and as a PR watch loop
// reports it live while it follows the PR (loop, loopEvent).
public struct PR: Decodable, Hashable {
  public var number: Int
  public var url: String
  public var title: String?
  public var state: String? // open | merged | closed, nil until first read
  public var draft: Bool?
  public var checks: String? // pass | fail | pending
  public var review: String? // approved | changes | required
  public var loop: Bool? // a PR watch loop (ticket-action.sh pr-event) follows it right now
  public var loopEvent: String?
  public var event: String? // its last change seen (engine/prs.mjs): merged, closed, ready, opened, approved, changes, ci_red, ci_green, feedback:<who>
  public var eventAt: String?

  public init(number: Int, url: String, title: String? = nil, state: String? = nil, draft: Bool? = nil, checks: String? = nil,
              review: String? = nil, loop: Bool? = nil, loopEvent: String? = nil) {
    (self.number, self.url, self.title, self.state, self.draft, self.checks, self.review, self.loop, self.loopEvent) =
      (number, url, title, state, draft, checks, review, loop, loopEvent)
  }

  public var stateLabel: String? {
    switch state {
    case "merged": return tr("fusionnée")
    case "closed": return tr("fermée")
    case "open": return draft == true ? tr("brouillon") : tr("ouverte")
    default: return nil
    }
  }

  public var reviewLabel: String? {
    switch review {
    case "approved": return tr("approuvée")
    case "changes": return tr("changements demandés")
    case "required": return tr("revue attendue")
    default: return nil
    }
  }

  // Whether the search value names it: a number prefix, or a status (open, draft, merged, closed, failing, changes).
  public func matches(_ v: String) -> Bool {
    switch v {
    case "open": return state == "open" && draft != true
    case "draft": return state == "open" && draft == true
    case "merged", "closed": return state == v
    case "failing": return checks == "fail" && state == "open"
    case "changes": return review == "changes" && state == "open"
    case "approved": return review == "approved" && state == "open"
    default: return String(number).hasPrefix(v)
    }
  }
}

public struct Topic: Decodable, Identifiable, Hashable {
  public var id: Int
  public var title: String
  public var url: String
  public var state: String
  public var section: String // you | todo | doing | done | ignored (closed ones only show while searching)
  public var unread: Bool
  public var kind: String
  public var minutes: Int
  public var notionStatus: String
  public var notionClosed: Bool
  public var muted: Bool
  public var log: String
  public var agents: [Agent]
  public var prs: [PR]
  public var parent: String? // the parent ticket's title (Notion parent relation)
  public var reminder: Reminder? // the user's reminder on it (engine/reminders.mjs)
  public var by: [String]? // who raised it: the creator and "Bug reported by"
  public var people: [String]? // everyone on it: creator and every people property (Dev, Owners, PM…)
  public var pilot: Int? // a pilot's own ticket: the pilot's agent id (no Notion page behind it)
  public var heldBy: Int? // the ticket of the live pilot whose queue holds this one
  public var seenAt: String? // when the user last read it in Crew: what came after is new

  public init(id: Int, title: String, state: String = "triaged", section: String = "todo", unread: Bool = false,
              kind: String = "comment", minutes: Int = 0, notionStatus: String = "", notionClosed: Bool = false,
              log: String = "", agents: [Agent] = [], prs: [PR] = [], parent: String? = nil, reminder: Reminder? = nil) {
    self.parent = parent
    self.id = id; self.title = title; self.url = ""; self.state = state; self.section = section; self.unread = unread
    self.kind = kind; self.minutes = minutes; self.notionStatus = notionStatus; self.notionClosed = notionClosed
    self.muted = false; self.log = log; self.agents = agents; self.prs = prs; self.reminder = reminder
  }

  public var best: Agent? { agents.first }
  public var isPilot: Bool { pilot != nil }
  // Waiting on its reminder: out of every list but Plus tard until it is due.
  public var snoozed: Bool { !closed && reminder != nil && reminder?.firedAt == nil }
  // Its reminder came due: it waits for the user until they act on it (closes the ticket, puts the reminder off or takes it
  // away); reading it is not enough.
  public var reminded: Bool { !closed && reminder?.firedAt != nil }
  public var closed: Bool { state == "done" || state == "ignored" }
  // Same rule as the pane: an open ticket with no Notion event for 3 days.
  public var stale: Bool { !closed && minutes >= 3 * 1440 && (best?.rank ?? 0) < 4 }

  // Titles often start with a "[Topic]" tag.
  public var tag: String? {
    guard title.hasPrefix("["), let end = title.firstIndex(of: "]") else { return nil }
    let t = title[title.index(after: title.startIndex)..<end].trimmingCharacters(in: .whitespaces)
    return t.isEmpty ? nil : t
  }

  public var bareTitle: String {
    guard title.hasPrefix("["), let end = title.firstIndex(of: "]") else { return title }
    let rest = title[title.index(after: end)...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? title : rest
  }

  public var entries: [Entry] { Entry.parse(log) }
}

// A reminder on a ticket: at a date, or once its merged PRs are in production.
public struct Reminder: Decodable, Hashable, Sendable {
  public var kind: String // date | prod
  public var dueAt: String?
  public var text: String
  public var firedAt: String?
  public init(kind: String, dueAt: String? = nil, text: String = "", firedAt: String? = nil) {
    self.kind = kind; self.dueAt = dueAt; self.text = text; self.firedAt = firedAt
  }
  public var due: Date? { Clock.parse(dueAt) }
  // "demain 10:00", "lun. 10:00", "le 22/12 à 10:00", or "en prod"
  public func when(now: Date = Date()) -> String {
    guard kind != "prod", let due else { return tr("en prod") }
    let cal = Calendar.current
    let time = due.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    if cal.isDate(due, inSameDayAs: now) { return tr("aujourd’hui %@", time) }
    if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(due, inSameDayAs: tomorrow) { return tr("demain %@", time) }
    if due.timeIntervalSince(now) < 6 * 86400 { return due.formatted(.dateTime.weekday(.abbreviated).locale(L10n.locale)) + " \(time)" }
    return tr("%@ à %@", due.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(L10n.locale)), time)
  }
}

// One log event. The log is "<ISO time> <kind>: <detail>" lines, latest last; a comment's extra lines follow its
// first one without a time.
public struct Entry: Hashable {
  public var date: Date?
  public var kind: String
  public var detail: String
  public var who: String? // who made it, when the poller knew: "<kind>@<name>: …"

  public init(date: Date?, kind: String, detail: String, who: String? = nil) { self.date = date; self.kind = kind; self.detail = detail; self.who = who }

  public static func parse(_ log: String) -> [Entry] {
    var out: [Entry] = []
    for raw in log.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if let (date, rest) = Self.stamped(line) {
        let kv = rest.split(separator: ":", maxSplits: 1)
        let token = kv.count > 1 ? String(kv[0]) : ""
        let at = token.firstIndex(of: "@")
        let kind = at.map { String(token[..<$0]) } ?? token
        let who = at.map { String(token[token.index(after: $0)...]) }.flatMap { $0.isEmpty ? nil : $0 }
        let detail = (kv.count > 1 ? String(kv[1]) : rest).trimmingCharacters(in: .whitespaces)
        out.append(Entry(date: date, kind: kind, detail: detail, who: who))
      } else if !out.isEmpty {
        out[out.count - 1].detail += "\n" + line
      }
    }
    for i in out.indices { out[i].detail = out[i].detail.trimmingCharacters(in: .whitespacesAndNewlines) }
    return out
  }

  private static func stamped(_ line: String) -> (Date, String)? {
    guard let space = line.firstIndex(of: " ") else { return nil }
    guard let date = Clock.parse(String(line[..<space])) else { return nil }
    return (date, String(line[line.index(after: space)...]))
  }

  // "Commentaire sur ton ticket : <text>" (English: "Comment on your ticket: <text>") → headline + body; a status change
  // reads as one line.
  private var colon: Range<String.Index>? {
    let fr = detail.range(of: " : "), en = detail.range(of: ": ")
    guard let fr, let en else { return fr ?? en }
    return fr.upperBound <= en.upperBound ? fr : en // the first colon, its French space with it
  }

  public var headline: String {
    if kind == "status", let r = colon { return tr("Statut : %@", String(detail[r.upperBound...])) }
    if ["comment", "mention"].contains(kind), let r = colon { return String(detail[..<r.lowerBound]) }
    return detail
  }

  public var body: String? {
    guard ["comment", "mention"].contains(kind), let r = colon else { return nil }
    let b = detail[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    return b.isEmpty ? nil : b
  }
}

public enum Clock {
  private static let frac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private static let plain = ISO8601DateFormatter()

  public static func parse(_ s: String?) -> Date? {
    guard let s, s.count >= 19, s.first?.isNumber == true else { return nil }
    return frac.date(from: s) ?? plain.date(from: s)
  }

  public static func age(_ minutes: Int) -> String {
    if minutes < 1 { return tr("à l’instant") }
    if minutes < 60 { return tr("%d min", minutes) }
    if minutes < 1440 { return tr("%d h", minutes / 60) }
    return tr("%d j", minutes / 1440)
  }

  // « il y a 3 min », « à l’instant » (not « il y a à l’instant »); capital: at a sentence's start.
  public static func relative(_ minutes: Int, capital: Bool = false) -> String {
    let s = minutes < 1 ? tr("à l’instant") : tr("il y a %@", age(minutes))
    return capital ? s.prefix(1).uppercased() + s.dropFirst() : s
  }

  // "14:07", local time.
  public static func hourMinute(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
  }

  public static func ago(_ date: Date?, now: Date = Date()) -> String {
    guard let date else { return "" }
    return age(max(0, Int(now.timeIntervalSince(date) / 60)))
  }
}

// What the user has to do on a ticket now, the panel's ↵.
public struct NextStep: Equatable {
  public enum Tone: Equatable { case amber, red, green, blue, cyan, neutral }
  public enum Action: Equatable { case goAgent(Int), done, openNotion, analyse, reopen }

  public var title: String
  public var subtitle: String
  public var button: String
  public var tone: Tone
  public var action: Action

  // The step answers an agent waiting on the user ("Répondre dans l’IDE"): the app opens the agent asking instead,
  // which the feed's best agent may not be.
  public static func answers(_ t: Topic, agent id: Int) -> Bool { t.best?.id == id && t.best?.rank == 5 }

  public static func of(_ t: Topic, now: Date = Date()) -> NextStep {
    if let p = t.pilot, !t.closed {
      return NextStep(title: tr("Pilote"), subtitle: tr("Sa page : sa file, ses agents, ce qu’il te demande."), button: tr("Ouvrir le pilote"),
                      tone: .blue, action: .goAgent(p))
    }
    if t.closed {
      return NextStep(title: t.state == "done" ? tr("Ticket terminé") : tr("Ticket ignoré"),
                      subtitle: tr("Il reste trouvable par la recherche, ses agents et ses PRs aussi."),
                      button: tr("Rouvrir le ticket"), tone: .neutral, action: .reopen)
    }
    if let a = t.best {
      let since = Clock.ago(Clock.parse(a.statusAt) ?? Clock.parse(a.startedAt), now: now)
      let tab = tr("onglet #%d %@ dans l’IDE", t.id, a.kind)
      switch a.rank {
      case 5:
        return NextStep(title: tr("L’agent %@ attend ton ok", AgentKind.label(a.kind)),
                        subtitle: since.isEmpty ? tab : tr("Depuis %@ · %@", since, tab),
                        button: tr("Répondre à l’agent"), tone: .blue, action: .goAgent(a.id))
      case 4:
        return NextStep(title: tr("L’agent %@ est en erreur", AgentKind.label(a.kind)), subtitle: tr("Erreur : relance-le depuis son %@.", tab),
                        button: tr("Ouvrir l’agent"), tone: .red, action: .goAgent(a.id))
      default: break
      }
    }
    if t.notionClosed {
      return NextStep(title: tr("Fermé dans Notion (%@)", t.notionStatus),
                      subtitle: tr("Rien ne bouge plus côté Notion : tu peux le clore ici."),
                      button: tr("Clore le ticket"), tone: .green, action: .done)
    }
    if t.unread {
      let last = t.entries.last
      return NextStep(title: tr("Nouveau : %@", last.map { $0.headline.lowercasedFirst } ?? tr("un événement Notion")),
                      subtitle: tr("%@ · lis-le dans Notion", Clock.relative(t.minutes, capital: true)),
                      button: tr("Ouvrir dans Notion"), tone: .blue, action: .openNotion)
    }
    if let a = t.best {
      switch a.rank {
      case 3:
        return NextStep(title: tr("L’agent %@ travaille", AgentKind.label(a.kind)), subtitle: tr("Rien à faire pour l’instant : il te préviendra."),
                        button: tr("Ouvrir l’agent"), tone: .cyan, action: .goAgent(a.id))
      case 2:
        return NextStep(title: tr("Agent %@ ouvert", AgentKind.label(a.kind)), subtitle: tr("Son onglet est ouvert dans l’IDE."),
                        button: tr("Ouvrir l’agent"), tone: .neutral, action: .goAgent(a.id))
      default:
        return NextStep(title: tr("Agent %@ en pause", AgentKind.label(a.kind)), subtitle: tr("Sa session reprend là où elle s’est arrêtée."),
                        button: tr("Reprendre l’agent"), tone: .neutral, action: .goAgent(a.id))
      }
    }
    return NextStep(title: tr("À prendre"), subtitle: tr("Analyse-le d’abord dans l’IDE (lecture seule), ou corrige-le avec ⌘F."),
                    button: tr("Lancer l’analyse"), tone: .blue, action: .analyse)
  }
}

extension String {
  var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

// A PR as gh reports it.
