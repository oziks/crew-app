import AppKit
import InboxCore
import InboxUI
import SwiftUI

// The data comes from `ticket-action.sh json` and every action goes through `ticket-action.sh <action> <id>`:
// the panel holds no inbox logic and never writes the DB itself. PR titles and states come from gh, on demand.

enum Tab: String, CaseIterable, Identifiable {
  case all, you, todo, doing, agents
  var id: String { rawValue }
  var label: String {
    switch self {
    case .all: return tr("Tout")
    case .you: return tr("À toi")
    case .todo: return tr("À faire")
    case .doing: return tr("En cours")
    case .agents: return tr("Agents")
    }
  }
}

struct ListSection: Identifiable {
  var id: String
  var label: String
  var items: [Topic]
  var folded = false // Plus tard: its count only, until opened
}

// The engine's agents, read from the panel (GET /agents on 127.0.0.1, ~/.notion-inbox/engine.json): what the ball
// rule needs to tell an agent at work from one waiting on the user. None when the engine is off: the rule still works
// from the feed alone.
struct EngineAgents {
  struct Config: Decodable { var port: Int; var token: String }
  static func read() async -> [EngineAgent] {
    guard let data = FileManager.default.contents(atPath: NSHomeDirectory() + "/.notion-inbox/engine.json"),
          let c = try? JSONDecoder().decode(Config.self, from: data) else { return [] }
    var r = URLRequest(url: URL(string: "http://127.0.0.1:\(c.port)/agents")!)
    r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
    r.timeoutInterval = 5
    struct R: Decodable { var agents: [EngineAgent] }
    guard let (body, _) = try? await URLSession.shared.data(for: r) else { return [] }
    return (try? EngineEvent.decoder.decode(R.self, from: body).agents) ?? []
  }
  // What Crew last saw of each agent (its own defaults): the same unread turns as in Crew.
  static var seen: [Int: Int] {
    let d = UserDefaults(suiteName: "local.notion-inbox.ide2")?.dictionary(forKey: "seenSeq") as? [String: Int] ?? [:]
    return Dictionary(uniqueKeysWithValues: d.compactMap { k, v in Int(k).map { ($0, v) } })
  }
}

struct PanelAction: Identifiable {
  var group: String
  var label: String
  var key: String
  var symbol: String
  var danger = false
  var perform: () -> Void
  var id: String { group + label }
}

@MainActor
final class Model: ObservableObject {
  @Published var topics: [Topic] = []
  @Published var agents: [EngineAgent] = []
  @Published var laterOpen = false
  // Each ticket's place on the board (InboxCore BallRules), as in Crew: worked out once per refresh, not per row.
  @Published private(set) var balls: [Int: (ball: Ball, why: BallWhy, line: String)] = [:]
  @Published var pollMinutes: Int?
  @Published var loadError: String?
  @Published var query = ""
  @Published var tab: Tab = .all
  @Published var selectedID: Int?
  @Published var summaries: [Int: TopicSummary] = [:] // the engine's, as in the IDE's ticket tab
  @Published var menuOpen = false
  @Published var menuQuery = ""
  @Published var menuIndex = 0
  @Published var toast: String?
  @Published var focusToken = 0
  @Published var shown = false
  @Published var presetsOpen = false
  @Published var suggestIndex = 0
  @Published var suggestDismissed: String? // the query the suggestions were closed on (Esc)
  var hotkeyLabel = "⌥ Space"

  var hide: () -> Void = {}
  var show: () -> Void = {}
  private let runner = Runner()
  private var toastTask: Task<Void, Never>?
  private var loading = false

  var search: SearchQuery { SearchQuery.parse(query) }

  var visible: [Topic] {
    let q = search
    return topics.filter { t in
      guard q.shows(t) else { return false }
      switch tab {
      case .all: break
      case .agents: if t.agents.isEmpty { return false }
      default: if t.section != tab.rawValue { return false }
      }
      return true
    }
  }

  // MARK: search suggestions

  var suggestions: [Suggestion] {
    if presetsOpen { return SearchQuery.suggestions(for: "") }
    if query.isEmpty || query == suggestDismissed { return [] }
    return Array(SearchQuery.suggestions(for: query, topics: topics).prefix(7))
  }

  var suggesting: Bool { !menuOpen && !suggestions.isEmpty }

  func accept(_ s: Suggestion? = nil) {
    let list = suggestions
    guard let pick = s ?? (list.indices.contains(suggestIndex) ? list[suggestIndex] : nil) else { return }
    presetsOpen = false
    suggestIndex = 0
    withAnimation(.snappy(duration: 0.2)) { query = pick.query }
  }

  func openPresets() {
    suggestIndex = 0
    withAnimation(.snappy(duration: 0.16)) { presetsOpen = true }
  }

  func queryChanged() {
    if presetsOpen && !query.isEmpty { presetsOpen = false }
    suggestIndex = 0
    if menuOpen { closeMenu() }
  }

  // Drops one filter from the search (its chip's ×).
  func remove(_ term: SearchQuery.Term) {
    let kept = query.split(whereSeparator: \.isWhitespace).filter { SearchQuery.parse(String($0)).terms.first != term }
    withAnimation(.snappy(duration: 0.2)) { query = kept.joined(separator: " ") + (kept.isEmpty ? "" : " ") }
  }

  // Direction C: the board's columns as lanes, one under the other: À moi first, by why (a request before a Notion
  // event), then who holds the rest; Plus tard folded. Closed tickets and those a pilot holds only come with a search.
  var sections: [ListSection] {
    let vis = visible
    var out: [ListSection] = Ball.allCases.compactMap { b in
      let items = vis.filter { balls[$0.id]?.ball == b }
        .sorted { (balls[$0.id]!.why, -$0.minutes) < (balls[$1.id]!.why, -$1.minutes) }
      guard !items.isEmpty else { return nil }
      return ListSection(id: "ball-\(b.rawValue)", label: b.title, items: items, folded: b == .later && !laterOpen && query.isEmpty)
    }
    if !query.isEmpty {
      let rest = vis.filter { balls[$0.id] == nil }
      if !rest.isEmpty { out.append(ListSection(id: "rest", label: tr("Clos ou dans un pilote"), items: rest)) }
    }
    return out
  }

  func line(_ t: Topic) -> String? { balls[t.id]?.line }

  private func place() {
    let attached = BallRules.attach(agents, to: topics)
    let seen = EngineAgents.seen
    var next: [Int: (ball: Ball, why: BallWhy, line: String)] = [:]
    for t in topics {
      if let b = BallRules.of(t, agents: attached, seen: seen) { next[t.id] = (b.ball, b.why, BallRules.line(t, why: b.why, agents: attached)) }
    }
    balls = next
  }

  var flat: [Topic] { sections.filter { !$0.folded }.flatMap(\.items) }
  var selected: Topic? { let f = flat; return f.first { $0.id == selectedID } ?? f.first }
  var next: NextStep? { selected.map { NextStep.of($0) } }

  // The ticket's PR the search names (pr:23614, or a bare number), shown on its row.
  func matchedPR(_ t: Topic) -> PR? { search.matchedPR(t) }

  func count(_ tab: Tab) -> Int {
    let open = topics.filter { !$0.closed }
    switch tab {
    case .all: return open.count
    case .agents: return open.filter { !$0.agents.isEmpty }.count
    default: return open.filter { $0.section == tab.rawValue }.count
    }
  }

  func activity(_ t: Topic) -> [Activity] { Activity.of(t, limit: 8) }

  // MARK: feed

  func refresh() {
    guard !loading else { return }
    loading = true
    Task {
      let r = await runner.script(["json"])
      loading = false
      guard r.status == 0 else {
        loadError = tr("ticket-action.sh json a échoué (%d)", Int(r.status))
        return
      }
      do {
        let feed = try Feed.decode(Data(r.stdout.utf8))
        let fresh = await EngineAgents.read()
        if feed.topics != topics || fresh != agents {
          withAnimation(.snappy(duration: 0.25)) { topics = feed.topics; agents = fresh; place() }
        }
        pollMinutes = feed.pollMinutes
        loadError = nil
      } catch {
        loadError = tr("Feed illisible : %@", error.localizedDescription)
      }
    }
  }

  // MARK: navigation

  func select(_ id: Int?) {
    withAnimation(.snappy(duration: 0.18)) { selectedID = id }
  }

  func move(_ d: Int) {
    if suggesting {
      let n = suggestions.count
      suggestIndex = (suggestIndex + d + n) % n
      return
    }
    if menuOpen {
      let n = filteredActions.count
      if n > 0 { menuIndex = (menuIndex + d + n) % n }
      return
    }
    let f = flat
    guard !f.isEmpty else { return }
    let i = f.firstIndex { $0.id == selected?.id } ?? 0
    select(f[max(0, min(f.count - 1, i + d))].id)
  }

  func submit() {
    if menuOpen {
      let a = filteredActions
      if a.indices.contains(menuIndex) { a[menuIndex].perform() }
    } else {
      primary()
    }
  }

  func escape() {
    if suggesting {
      if presetsOpen { presetsOpen = false } else { suggestDismissed = query }
    } else if menuOpen { closeMenu() }
    else if !query.isEmpty { query = "" }
    else { hide() }
  }

  func toggleMenu() {
    guard selected != nil else { return }
    if menuOpen { closeMenu(); return }
    menuQuery = ""
    menuIndex = 0
    withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) { menuOpen = true }
  }

  func closeMenu() {
    withAnimation(.snappy(duration: 0.14)) { menuOpen = false }
    focusToken += 1
  }

  func flash(_ text: String) {
    toastTask?.cancel()
    withAnimation(.snappy(duration: 0.2)) { toast = text }
    toastTask = Task {
      try? await Task.sleep(for: .seconds(2.6))
      if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { toast = nil } }
    }
  }

  // MARK: actions

  func primary() {
    guard let t = selected, let n = next else { return }
    run(n.action, t)
  }

  private func run(_ action: NextStep.Action, _ t: Topic) {
    switch action {
    case .goAgent(let id): inIDE(t, "agent", agent: id, request: NextStep.answers(t, agent: id))
    case .done: change(t, "done", tr("→ Terminé"))
    case .openNotion: openNotion(t)
    case .analyse: inIDE(t, "analyse")
    case .reopen: change(t, "triaged", tr("rouvert → À faire"))
    }
  }

  var actions: [PanelAction] { selected.map(actions(for:)) ?? [] }

  var filteredActions: [PanelAction] {
    let q = menuQuery.trimmingCharacters(in: .whitespaces).lowercased()
    return q.isEmpty ? actions : actions.filter { $0.label.lowercased().contains(q) }
  }

  // The shared list (InboxCore TicketActions, the IDE shows the same): the panel performs agents in the IDE.
  func actions(for t: Topic) -> [PanelAction] {
    TicketActions.of(t).map { a in
      PanelAction(group: a.group, label: a.label, key: a.key, symbol: a.symbol, danger: a.danger) { self.perform(a, t) }
    }
  }

  private func perform(_ a: TicketAction, _ t: Topic) {
    switch a.op {
    case .next(let step): run(step, t)
    case .fix: inIDE(t, "fix")
    case .newFix: inIDE(t, "new-fix")
    case .analyse: inIDE(t, "analyse")
    case .chat: inIDE(t, "chat")
    case .openIDE: inIDE(t, "open")
    case .openAgent(let id): inIDE(t, "agent", agent: id)
    case .status(let state): change(t, state, a.done)
    case .notion: openNotion(t)
    case .seenAll: seenAll()
    case .remind: inIDE(t, "remind")
    case .unremind: inIDE(t, "unremind")
    case .wait: inIDE(t, "wait")
    }
  }

  func perform(key: String) {
    actions.first { $0.key == key }?.perform()
  }

  func openAgent(_ t: Topic, _ agent: Agent) { inIDE(t, "agent", agent: agent.id) }
  func openURL(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }

  // The ticket's page, opened by macOS itself (the app's Notion, else the browser): `ticket-action.sh open` goes
  // through `rex open`, which needs a Rex terminal and does nothing from here. Opening it marks it read, as there.
  private func openNotion(_ t: Topic) {
    guard let url = URL(string: t.url), !t.url.isEmpty else { flash(tr("#%d n’a pas d’URL Notion", t.id)); return }
    menuOpen = false
    hide()
    NSWorkspace.shared.open(url)
    if t.unread {
      Task {
        _ = await runner.script(["seen", "\(t.id)"])
        refresh()
      }
    }
  }

  // "Dépiler": the search's open tickets go to a pilot in the IDE, which asks for the instruction and the pace.
  var queueable: Int { flat.filter { !$0.closed }.count }

  func pilot() {
    guard !query.trimmingCharacters(in: .whitespaces).isEmpty, queueable > 0 else {
      flash(tr("Filtre d’abord les tickets à dépiler (ex. by:sacha is:open)")); return
    }
    var c = URLComponents(string: "inbox-ide://pilot")!
    c.queryItems = [URLQueryItem(name: "query", value: query.trimmingCharacters(in: .whitespaces))]
    menuOpen = false
    hide()
    if let u = c.url, NSWorkspace.shared.open(u) { return }
    show()
    flash(tr("Crew introuvable : lance app/build.sh"))
  }

  // "Nouveau ticket" (⌘N): the IDE's sheet, where a title makes one ticket and a pasted text goes to a drafting agent.
  func newTicket() {
    menuOpen = false
    hide()
    if let u = URL(string: "inbox-ide://new-ticket"), NSWorkspace.shared.open(u) { return }
    show()
    flash(tr("Crew introuvable : lance app/build.sh"))
  }

  // Hands the ticket to the IDE (launched if needed), which opens its agent or starts one: the panel steps aside at once.
  // request: opened for what an agent asks, Crew lands on the agent asking (the panel does not know which one).
  private func inIDE(_ t: Topic, _ action: String, agent: Int? = nil, request: Bool = false) {
    menuOpen = false
    hide()
    if let u = URL(string: InboxLinks.ide(topic: t.id, action, agent: agent, request: request)), NSWorkspace.shared.open(u) { return }
    show()
    flash(tr("Crew introuvable : lance app/build.sh"))
  }


  // A state change: applied here first so the list answers at once, then the feed confirms it.
  private func change(_ t: Topic, _ action: String, _ label: String) {
    if menuOpen { closeMenu() }
    if (action == "done" || action == "ignored") && query.isEmpty {
      let f = flat
      if let i = f.firstIndex(where: { $0.id == t.id }) {
        selectedID = (f.indices.contains(i + 1) ? f[i + 1] : (i > 0 ? f[i - 1] : nil))?.id
      }
    }
    withAnimation(.snappy(duration: 0.25)) {
      if let i = topics.firstIndex(where: { $0.id == t.id }) {
        // Every action marks the ticket read (mark_seen); À toi then keeps it only while an agent waits.
        topics[i].unread = false
        if action != "seen" { topics[i].state = action }
        let waits = (topics[i].best?.rank ?? 0) >= 4
        topics[i].section = topics[i].closed ? topics[i].state
          : waits ? "you" : (topics[i].state == "doing" ? "doing" : "todo")
      }
    }
    flash("#\(t.id) \(label)")
    Task {
      let r = await runner.script([action, "\(t.id)"])
      if r.status != 0 { flash(tr("#%d %@ a échoué : voir ~/.notion-inbox/pane.log", t.id, action)) }
      refresh()
    }
  }

  private func seenAll() {
    if menuOpen { closeMenu() }
    let n = topics.filter { $0.unread && !$0.closed }.count
    withAnimation(.snappy(duration: 0.25)) {
      for i in topics.indices where topics[i].unread && !topics[i].closed {
        topics[i].unread = false
        if topics[i].section == "you" && (topics[i].best?.rank ?? 0) < 4 {
          topics[i].section = topics[i].state == "doing" ? "doing" : "todo"
        }
      }
    }
    flash(n > 1 ? tr("%d tickets marqués lus", n) : tr("%d ticket marqué lu", n))
    Task {
      _ = await runner.script(["seen-all"])
      refresh()
    }
  }
}


// Runs ticket-action.sh (and gh) with the user's login PATH (the scripts need sqlite3, jq, node and claude), as
// a GUI app starts with a bare environment.
