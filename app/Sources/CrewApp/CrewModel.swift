import AppKit
import Observation
import CrewCore
import CrewUI
import SwiftUI

// Crew's state: the inbox (ticket-action.sh json), the engine's agents, the open agent tabs and their transcripts,
// kept live by the engine's event stream.
@MainActor
@Observable
final class CrewModel {
  // The last conversation drawn at its bottom, and when: the selftest times ticket and tab switches with it.
  @ObservationIgnored nonisolated(unsafe) static var landed: (agent: Int, at: Date) = (0, .distantPast)
  var topics: [Topic] = []
  var agents: [EngineAgent] = []
  var transcripts: [Int: Transcript] = [:]
  var tabs: [Int] = [] // agent ids, in tab order
  var activeTab: Int?
  var selectedTopic: Int?
  var selectedPilot: Int? // an agent with no ticket (a pilot, a ticket drafter) shown in the middle, instead of a ticket
  var queues: [Int: PilotQueue] = [:]
  var pilotDraft: PilotDraft? // the launch sheet, open
  var launchDraft: LaunchDraft? // an analyse or a fix about to start: the user's context first
  var remindDraft: RemindDraft? // "Me le rappeler…": when, and what to do then
  var focusedCard: [Int: String] = [:] // per agent, the card ⌘↵ acts on (else its oldest still open)
  var ticketFront: [Int: Int] = [:] // per ticket, the agent whose item is in front of the ticket page's stack
  var expandedCard: String? // the card read in full, in place in the dock
  var questionPicks: [String: [Int: Set<String>]] = [:] // per request, a question card's options picked
  var questionOther: [String: [Int: String]] = [:] // per request, the answer typed instead
  var notes: [Int: String] = [:] // the user's context per ticket, as the engine keeps it
  var shots: [Int: [Shot]] = [:] // per ticket, its agents' screenshots, newest first (Gallery.swift)
  var notices: [Int: [Notice]] = [:] // per ticket, the notifications that named it (its history's marks)
  var agentNotices: [Int: [Notice]] = [:] // per agent, the ones it set off (marks in its conversation)
  var branches: [Int: BranchState] = [:] // per ticket, its agent's branch while it has no PR (engine GET /topics/:id/branch)
  var viewer: ShotViewing? // the screenshot shown full size over the window
  var slide: [Int: String] = [:] // per ticket, the side column's slide scrolled to this screenshot
  var jump: [Int: Int] = [:] // per agent, the event its conversation scrolls to once (« Voir dans l'échange »)
  @ObservationIgnored var shotHover: String? // the thumbnail under the pointer: Espace opens it
  var query = ""
  var drafts: [Int: String] = [:]
  var toast: String?
  // A failure stays until the user reads it (red, with Réessayer); a state change offers ⌘Z for a few seconds.
  var toastFailed = false
  var toastAction: (label: String, run: () -> Void)?
  var connected = false
  // The Network view: its demo (--network-demo, or its bar's switch), and where live events go while it is open.
  var networkDemo = CommandLine.arguments.contains("--network-demo")
  @ObservationIgnored var networkSink: ((EngineEvent) -> Void)?
  var sendHook: ((Int) -> Void)? // the self-test's stub: nothing reaches the engine
  // Focus, mirrored from the views, so the key monitor knows where a key goes; the tokens move the focus.
  var searchFocused = false
  var composerFocused = false
  var focusSearch = 0
  var focusComposer = 0
  // Search suggestions, as in the panel.
  var presetsOpen = false
  var suggestIndex = 0
  var suggestDismissed: String?

  // Crew (the rail layout, its own app bundle): the scope shown, and per agent the last event the user saw.
  var scope: Scope = .waiting
  var seen: [Int: Int] = (Store.defaults.dictionary(forKey: "seenSeq") as? [String: Int])
    .map { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in Int(k).map { ($0, v) } }) } ?? [:]
  @ObservationIgnored var seedSeen = Store.defaults.dictionary(forKey: "seenSeq") == nil
  var gPending = false // G was pressed: the next letter picks a scope
  // The window's tabs, in the user's order: spaces' lists, tickets and pilots. Never empty: T'attend comes back.
  var pages: [Page] = Page.restore()
  var page: Page = .space(.waiting) // the tab in front (or the assistant, behind the bar's Crew pill)
  var origins: [Page: Page] = Page.restoreOrigins() // the tab each one was opened from
  var spaces: [Scope: SpaceState] = [:] // each space's list as left, while another tab is in front
  var beforeAssistant: Page? // the tab the assistant was opened over: ⌘W and Esc go back to it
  var peek = false // Espace: the cursor's ticket beside the table
  var pilotCursor: Int? // the cursor in Pilotes
  var ticketsView: Scope = .doing // the Tickets page's last view
  var blurSearch = 0

  let engine = EngineClient()
  let runner = Runner()

  // MARK: inbox

  var search: SearchQuery { SearchQuery.parse(query) }

  struct Section: Identifiable { var id: String; var title: String; var rows: [Row] }

  // A ticket's most urgent agent, whether the engine runs it or it dates from before the engine.
  struct Badge: Equatable {
    var kind: String
    var status: String // input | failed | working | open | ended
    var engineId: Int? // nil: an agent from before the engine
    var earlierId: Int?
    var earlier: Bool { engineId == nil }
  }
  struct Row: Identifiable { var topic: Topic; var badge: Badge?; var id: Int { topic.id } }

  func badge(_ t: Topic) -> Badge? {
    let engineIds = Set(agents.map(\.id))
    let live = agents.filter { $0.topicId == t.id && $0.status != "ended" }.max { rank($0) < rank($1) }
    let earlier = t.agents.filter { !engineIds.contains($0.id) }.max { $0.rank < $1.rank }
    let earlierStatus: [Int: String] = [5: "input", 4: "failed", 3: "working", 2: "open", 1: "ended"]
    let earlierRank = earlier.map { $0.rank } ?? 0
    if let live, rank(live) >= earlierRank - 1 || earlierRank < 3 { return Badge(kind: live.kind, status: live.status, engineId: live.id) }
    if let earlier, earlier.rank >= 2 { return Badge(kind: earlier.kind, status: earlierStatus[earlier.rank] ?? "ended", earlierId: earlier.id) }
    if let any = agents.filter({ $0.topicId == t.id }).first { return Badge(kind: any.kind, status: any.status, engineId: any.id) }
    return earlier.map { Badge(kind: $0.kind, status: "ended", earlierId: $0.id) }
  }

  // Agents first, by urgency (waiting for the user, then at work), then the inbox's own sections.
  var sections: [Section] {
    let s = search
    let shown = topics.filter(s.shows)
    var used = Set<Int>()
    let rows = shown.map { Row(topic: $0, badge: badge($0)) }
    func take(_ title: String, _ id: String, _ list: [Row]) -> Section? {
      let list = list.filter { used.insert($0.topic.id).inserted }
      return list.isEmpty ? nil : Section(id: id, title: title, rows: list)
    }
    return [
      take(tr("Agents qui t’attendent"), "waiting", rows.filter { ["input", "failed"].contains($0.badge?.status) }),
      take(tr("Au travail"), "working", rows.filter { $0.badge?.status == "working" }),
      take(tr("À toi"), "you", rows.filter { $0.topic.section == "you" }),
      take(tr("En cours"), "doing", rows.filter { $0.topic.section == "doing" }),
      take(tr("À faire"), "todo", rows.filter { $0.topic.section == "todo" }),
      take(tr("Plus tard"), "later", rows.filter { $0.topic.section == "later" }),
      take(tr("Fermés"), "closed", rows.filter { $0.topic.closed }),
    ].compactMap { $0 }
  }

  var flat: [Row] {
    scopeSections.flatMap(\.rows).map { Row(topic: $0.topic, badge: badge($0.topic)) }
  }

  private func rank(_ a: EngineAgent) -> Int {
    switch a.status { case "input": return 5; case "failed": return 4; case "working": return 3; default: return 1 }
  }

  var topic: Topic? { topics.first { $0.id == selectedTopic } }
  func agents(of topic: Int) -> [EngineAgent] { agents.filter { $0.topicId == topic } }
  func agent(_ id: Int) -> EngineAgent? { agents.first { $0.id == id } }

  // MARK: lifecycle

  func boot() {
    // At launch, the first space's tab in front (T'attend unless the user moved it).
    if let first = pages.first(where: \.isSpace), first != page { go(first) }
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      MainActor.assumeIsolated { (self?.handle(e) ?? false) ? nil : e }
    }
    Task { await refreshFeed() }
    Task { await refreshAgents() }
    Task { await listen() }
    Task {
      // The plan's usage, every minute (the engine keeps it a minute too).
      while !Task.isCancelled {
        if let u = try? await engine.usage(), u != usage { usage = u }
        try? await Task.sleep(for: .seconds(60))
      }
    }
    Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(30))
        await refreshFeed()
      }
    }
  }

  func refreshFeed() async {
    let r = await runner.script(["json"])
    if r.status == 0, let feed = try? Feed.decode(Data(r.stdout.utf8)) {
      topics = feed.topics
      if selectedTopic == nil { selectedTopic = flat.first?.topic.id }
    } else {
      flash(tr("Inbox illisible (ticket-action.sh json)"))
    }
  }

  func refreshAgents() async {
    do {
      let fresh = try await engine.agents()
      if fresh != agents { agents = fresh } // no redraw when nothing changed
      if seedSeen { // first launch: what already happened counts as seen, so nothing old shows as unread
        seedSeen = false
        seen = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0.lastSeq) })
        saveSeen()
      }
      let live = Dictionary(uniqueKeysWithValues: fresh.compactMap { a in a.activity.map { (a.id, $0) } })
      if live != activities { activities = live }
      connected = true
      prefetch()
      // The assistant has the bar's Crew pill, never a tab: one saved before goes.
      if pages.contains(where: isAssistant) {
        pages.removeAll(where: isAssistant)
        Page.save(pages)
      }
      if tabPages.isEmpty, !onAssistant { openAssistant() } // no tab left: Crew in front
      if activeTab == nil, let t = topic, let id = badge(t)?.engineId { await open(id) }
    } catch {
      connected = false
    }
  }

  // The live stream; it reconnects (and catches up from each tab's last event) when the engine restarts.
  private func listen() async {
    while !Task.isCancelled {
      do {
        for try await e in engine.stream() {
          connected = true
          apply(e)
        }
      } catch {}
      connected = false
      try? await Task.sleep(for: .seconds(2))
      await refreshAgents()
      for id in transcripts.keys { await catchUp(id) }
    }
  }

  var usage: Usage?

  // Working agents' live activity (spinner line), from the stream and the agent list.
  var activities: [Int: AgentActivity] = [:]

  private func apply(_ e: EngineEvent) {
    networkSink?(e)
    if e.type == "activity" {
      let a = AgentActivity(e.data)
      if activities[e.agentId] != a { activities[e.agentId] = a }
      return
    }
    if transcripts[e.agentId] != nil { transcripts[e.agentId]!.apply(e) }
    // A screenshot: its ticket's gallery, when one is loaded, reads its list again (captions are the engine's).
    if e.type == "tool_result", e.data["images"]?.array.isEmpty == false, let t = agent(e.agentId)?.topicId, shots[t] != nil {
      Task { await loadShots(t) }
    }
    // A pilot's queue moves with its tools and with its children's status.
    if e.type == "pilot" { Task { await refreshQueue(e.agentId); await refreshAgents() }; return }
    if e.type == "status", let parent = agent(e.agentId)?.parentId { Task { await refreshQueue(parent) } }
    if e.type == "status" || agent(e.agentId) == nil {
      Task {
        await refreshAgents()
        if e.data["status"]?.string == "input" { await refreshFeed() }
      }
    }
  }

  func catchUp(_ id: Int) async {
    guard let events = try? await engine.events(id, after: transcripts[id]?.lastSeq ?? 0) else { return }
    let base = transcripts[id] ?? Transcript()
    // Built off the main thread: a long conversation never blocks the window.
    let t = await Task.detached(priority: .userInitiated) { var t = base; for e in events { t.apply(e) }; return t }.value
    if (transcripts[id]?.lastSeq ?? 0) < t.lastSeq { transcripts[id] = t }
  }

  // Live agents' conversations loaded ahead, one at a time in the background: switching tickets or tabs then draws
  // from memory and never waits for the engine.
  @ObservationIgnored private var prefetching = false
  func prefetch() {
    guard !prefetching else { return }
    let ids = agents.filter { $0.status != "ended" && transcripts[$0.id] == nil }.map(\.id)
    guard !ids.isEmpty else { return }
    prefetching = true
    Task {
      for id in ids { await catchUp(id) }
      prefetching = false
    }
  }

  // MARK: tabs

  // Shows an agent's tab in the same frame (from memory), then brings its newest events.
  func show(_ id: Int) {
    if !onSpace { leave(for: id) } // the table only moves a cursor: nothing is read there
    if selectedPilot != nil, agent(id)?.topicId != nil { selectedPilot = nil } // an agent's tab: back to its ticket
    if ticketTab { ticketTab = false }
    if closedTabs.contains(id) { closedTabs.remove(id) }
    if !tabs.contains(id) { tabs.append(id) }
    if activeTab != id { activeTab = id }
    if let a = agent(id), selectedTopic != a.topicId { selectedTopic = a.topicId }
    if !onSpace, let t = agent(id)?.topicId { lastSub[t] = id } // a cursor moved in a table is not a sub-tab left
    Task { await catchUp(id) }
  }

  func open(_ id: Int) async {
    show(id)
    await catchUp(id)
  }

  // Closing a tab hides it; its agent goes on, and comes back from the ticket's agents. Stopping ends the agent.
  // Agent tabs the user closed on a ticket: kept across launches, or they all came back.
  var closedTabs: Set<Int> = Set(Store.defaults.array(forKey: "closedTabs") as? [Int] ?? []) {
    didSet { Store.defaults.set(Array(closedTabs), forKey: "closedTabs") }
  }

  func close(_ id: Int) {
    let list = topicTabs
    let i = list.firstIndex { $0.id == id }
    closedTabs.insert(id)
    tabs.removeAll { $0 == id }
    if activeTab == id {
      let rest = list.filter { $0.id != id }
      activeTab = i.flatMap { rest.indices.contains($0) ? rest[$0].id : rest.last?.id }
    }
  }

  // Renamed tabs: AgentNames, shared with the panel.
  var names: [Int: String] = AgentNames.all()
  var renaming: Int?
  var showArchived = false // the assistant's list: its archived conversations unfolded
  var settingsEdit: String? // the setting edited in place on the settings' page, by its key

  func rename(_ id: Int, _ name: String) {
    AgentNames.set(id, name)
    names = AgentNames.all()
    renaming = nil
  }

  func closeOthers(_ id: Int) { for a in topicTabs where a.id != id { close(a.id) } }

  func kill(_ id: Int) {
    stop(id)
    close(id)
  }

  func select(_ topic: Topic) {
    selectedPilot = nil
    selectedTopic = topic.id
    ticketTab = false
    // The agent asking the user something comes forward (the oldest ask first), else its most urgent engine agent; a
    // ticket without one shows its earlier agent or how to start one. A tab come back to restores its sub-tab after (go).
    if let id = askingAgent(of: topic.id)?.id ?? badge(topic)?.engineId ?? agents(of: topic.id).first?.id {
      show(id)
    } else {
      activeTab = nil
    }
  }

  // The tab shown in the middle: the selected ticket's.
  // The selected ticket's tab: the one the user opened, else its most urgent live agent. A ticket only shows how to
  // start one when none of its agents is live.
  // The ticket tab (summary, history) instead of an agent; summaries as the engine gives them.
  var ticketTab = false
  var summaries: [Int: TopicSummary] = [:]

  func showTicket() {
    ticketTab = true
    if !onSpace, let t = selectedTopic { lastSub[t] = 0 }
  }

  // Per ticket, the sub-tab the user was on (0: Ticket): coming back to its tab (⌃⇥, the bar) finds it as they left it.
  var lastSub: [Int: Int] = [:]

  var shownTab: Int? {
    guard let topic = selectedTopic, !ticketTab else { return nil }
    if let id = activeTab, agent(id)?.topicId == topic { return id }
    return agents(of: topic).filter { $0.status != "ended" && !closedTabs.contains($0.id) }.max { (rank($0), $0.id) < (rank($1), $1.id) }?.id
  }

  // MARK: pilots

  // Pilots in the sidebar: the live ones, and the one shown.
  var pilots: [EngineAgent] { agents.filter { $0.kind == "pilot" && ($0.status != "ended" || $0.id == selectedPilot) } }

  func selectPilot(_ id: Int) {
    selectedPilot = id
    Task { await catchUp(id); if agent(id)?.kind == "pilot" { await refreshQueue(id) } }
  }

  func refreshQueue(_ id: Int) async {
    if let q = try? await engine.pilot(id), q != queues[id] { queues[id] = q }
  }

  struct RemindDraft: Equatable {
    var topic: Int
    var line: String // "demain 10h lancer le backfill", "en prod : lancer le backfill"
    var parsed: ReminderText? { ReminderText.parse(line) }
  }

  struct LaunchDraft: Equatable {
    var topic: Int
    var kind: String // analyse or fix
    var text: String
  }

  struct PilotDraft: Equatable {
    var name: String
    var text = ""
    var parallel = 2
    var query: String
    var topics: [Int]
  }

  // The open tickets the search shows, in its order: the queue "Dépiler" proposes.
  var queueable: [Int] { flat.map(\.topic).filter { !$0.closed }.map(\.id) }

  // "by:sacha is:open" → "Retours de Sacha"; any other search names the queue after itself.
  static func pilotName(_ query: String) -> String {
    let q = SearchQuery.parse(query)
    if let by = q.terms.first(where: { $0.key == "by" && !$0.negated })?.values.first { return tr("Retours de %@", by.capitalized) }
    if let who = q.terms.first(where: { $0.key == "people" && !$0.negated })?.values.first { return tr("Tickets de %@", who.capitalized) }
    return tr("File : %@", query.trimmingCharacters(in: .whitespaces))
  }

  func openPilotSheet() {
    let ids = queueable
    guard !query.trimmingCharacters(in: .whitespaces).isEmpty, !ids.isEmpty else {
      flash(tr("Filtre d’abord les tickets à dépiler (ex. by:sacha is:open)")); return
    }
    pilotDraft = PilotDraft(name: Self.pilotName(query), query: query.trimmingCharacters(in: .whitespaces), topics: ids)
  }

  func launchPilot() {
    guard let d = pilotDraft, !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    pilotDraft = nil
    flash(tr("Lancement du pilote « %@ »…", d.name))
    Task {
      do {
        let id = try await engine.startPilot(topics: d.topics, text: d.text, name: d.name, query: d.query)
        if d.parallel != 1 { try await engine.setPilot(id, parallel: d.parallel) }
        await refreshAgents()
        focusPilot(id)
      } catch { flash(error.localizedDescription) }
    }
  }

  func setPilot(_ id: Int, parallel: Int? = nil, paused: Bool? = nil) {
    Task {
      do { try await engine.setPilot(id, parallel: parallel, paused: paused); await refreshQueue(id); await refreshAgents() }
      catch { flash(error.localizedDescription) }
    }
  }

  // A ticket of the queue: the ticket, with its child's tab when it has one.
  func openQueued(_ item: PilotItem) {
    guard let t = topics.first(where: { $0.id == item.topicId }) else { flash(tr("#%d n’est plus dans l’inbox", item.topicId)); return }
    query = ""
    open(page: .ticket(t.id), after: page) // a tab beside its pilot
    if let child = item.childId { show(child) } else { showTicket() }
  }

  // MARK: keyboard

  // ↵ on a ticket: its engine agent takes the keyboard; an earlier one is taken over first.
  // ↵ on a ticket: its suggested next step, the panel's ↵.
  func primary() {
    guard let t = topic else { return }
    next(NextStep.of(t).action)
  }

  // MARK: actions, the shared list (CrewCore TicketActions, the panel shows the same)

  // The ticket the keys act on: the one on screen (its page, or the row under the table's cursor), never one left
  // selected behind a pilot or the assistant.
  var target: Topic? {
    switch page {
    case .ticket(let id): topics.first { $0.id == id }
    case .pilot, .settings, .network: nil
    case .space: topic
    }
  }
  // The agent on screen: the ticket's shown tab, or the page's own agent (a pilot, a draft, the assistant).
  var visibleAgent: Int? {
    switch page {
    case .ticket: shownTab
    case .pilot(let id): id
    case .space, .settings, .network: nil
    }
  }

  var topicActions: [TicketAction] { target.map { TicketActions.of($0, inCrew: true) } ?? [] }
  var paletteOpen = false
  var paletteQuery = ""
  var paletteIndex = 0
  var recentPages: [Page] = [] // the tabs brought to the front, the latest first: the palette's recent tabs
  var pendingAgent: [Int: Int] = [:] // per ticket opened behind (⌘↵ on an agent), the agent's tab to show once in front
  var settingsAnchor: String? // the settings' page or section the palette asked for: its page opened, scrolled to it
  var settingsPage = "Général" // the settings' page shown, kept while Crew runs

  // The open ticket's actions, the palette's first group: the suggested step listed once, not again under its own group.
  var paletteActions: [TicketAction] {
    var list = topicActions
    if case .next(let step)? = list.first?.op {
      let same: TicketAction.Op? = switch step {
      case .done: .status("done")
      case .reopen: .status("triaged")
      case .openNotion: .notion
      case .analyse: .analyse
      case .goAgent(let id): .openAgent(id)
      }
      list = [list[0]] + list.dropFirst().filter { $0.op != same }
    }
    return list
  }

  // The conversation's measure: about 100 characters of prose, so tables, diffs and logs the agent returns
  // keep their lines (668 cut them at 75 and left half the window empty).
  static let measure: CGFloat = 880

  // An agent's name everywhere in Crew (tabs, lists): see AgentNames.display.
  func title(_ a: EngineAgent) -> String {
    AgentNames.display(a.id, kind: a.kind, label: a.label, startedAt: a.startedAt, custom: names[a.id])
  }

  func perform(_ a: TicketAction) {
    paletteOpen = false
    guard let t = target else { return }
    switch a.op {
    case .next(let step): next(step)
    case .fix:
      if let f = agents(of: t.id).first(where: { $0.kind == "fix" && $0.status != "ended" }) { Task { await open(f.id); focusComposer += 1 } }
      else { start("fix") }
    case .newFix: start("fix")
    case .analyse: start("analyse")
    case .chat: start("chat")
    case .openCrew: break
    case .openAgent(let id): next(.goAgent(id))
    case .status(let state): change(state, a.done)
    case .notion: openNotion()
    case .seenAll: seenAll()
    case .remind: openRemind()
    case .unremind: clearReminder()
    case .wait: openWait()
    }
  }

  func togglePalette() {
    paletteQuery = ""
    paletteOpen.toggle()
    paletteIndex = paletteFirst
  }

  // An agent from before the engine continues here: its conversation comes along, and the engine runs it from now on.
  func adopt(_ earlier: Int) {
    flash(tr("Reprise de l’agent dans Crew…"))
    Task {
      do {
        let id = try await engine.adopt(earlier)
        await refreshAgents()
        await refreshFeed()
        await open(id)
        focusComposer += 1
      } catch { flash(error.localizedDescription) }
    }
  }

  // A long ticket session started over: a new agent with a recap of this one opens in its place (the old tab closes,
  // the old agent ends with its session kept). The user's gesture only.
  func freshAgent(_ id: Int) {
    Task {
      do {
        let next = try await engine.fresh(id)
        await refreshAgents()
        await open(next)
        close(id)
        show(next)
        focusComposer += 1
      } catch { flash(error.localizedDescription) }
    }
  }

  func move(_ d: Int) {
    if suggesting {
      let n = suggestions.count
      suggestIndex = (suggestIndex + d + n) % n
      return
    }
    if onSpace { moveCursor(d) }; return
    let f = flat
    guard !f.isEmpty else { return }
    let i = f.firstIndex { $0.topic.id == selectedTopic } ?? -1
    select(f[max(0, min(f.count - 1, i + d))].topic)
  }

  func escape() {
    if suggesting { if presetsOpen { presetsOpen = false } else { suggestDismissed = query } }
    else if !query.isEmpty { query = "" }
  }

  // The middle's tabs: the selected ticket's agents, the live ones first.
  var topicTabs: [EngineAgent] {
    guard let id = selectedTopic else { return [] }
    // Open tabs: the ticket's live agents not closed, plus the one shown (an ended agent reopened to read it).
    return agents(of: id).filter { ($0.status != "ended" && !closedTabs.contains($0.id)) || $0.id == activeTab }
      .sorted { $0.id < $1.id }
  }

  // MARK: new ticket

  struct TicketDraft: Equatable {
    var text = ""
    var base: String?
  }
  var ticketDraft: TicketDraft? // the "Nouveau ticket" sheet, open
  var bases: [NotionBase] = [] // the watched Notion databases, read once from the engine
  static let lastBase = "newTicketBase"

  // Agents drafting tickets from a text: the live ones, and the one shown.

  func openNewTicket() {
    paletteOpen = false
    pilotDraft = nil
    ticketDraft = TicketDraft(base: NewTicket.base(bases, last: UserDefaults.standard.string(forKey: Self.lastBase)))
    guard bases.isEmpty else { return }
    Task {
      do {
        bases = try await engine.bases()
        if ticketDraft != nil, ticketDraft?.base == nil { ticketDraft?.base = NewTicket.base(bases, last: UserDefaults.standard.string(forKey: Self.lastBase)) }
      } catch { flash(error.localizedDescription) }
    }
  }

  // A title: the ticket now, then opened. A longer text: to Crew, which cuts it into a numbered draft and creates
  // nothing before the user's go (its MCP rules), in the conversation they are used to.
  func submitNewTicket() {
    guard let d = ticketDraft else { return }
    let text = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if NewTicket.isDraft(text) {
      ticketDraft = nil
      askAssistant(tr("Découpe ce texte en tickets Notion : montre-moi le brouillon, ne crée rien avant mon go.") + "\n\n" + text)
      return
    }
    guard let base = d.base else { flash(tr("Choisis une base")); return }
    UserDefaults.standard.set(base, forKey: Self.lastBase)
    ticketDraft = nil
    flash(tr("Création du ticket…"))
    Task {
      do {
        let r = try await engine.createTicket(base: base, title: text)
        await refreshFeed()
        query = ""
        if let t = topics.first(where: { $0.id == r.topicId }) { focus(t) }
        flash(r.existed ? tr("Déjà dans l’inbox : #%d", r.topicId) : tr("#%d créé dans Notion", r.topicId))
      } catch { flash(error.localizedDescription) }
    }
  }

  // ⌘1 the ticket, ⌘2… its agents.
  func switchTab(_ n: Int) {
    if n == 0 { showTicket(); return }
    let list = topicTabs
    guard list.indices.contains(n - 1) else { return }
    show(list[n - 1].id)
  }

  // Keys the window sees first: list navigation and search completion from the search field (or from nowhere),
  // tabs from anywhere. The composer keeps its keys.
  func handle(_ e: NSEvent) -> Bool {
    if viewer != nil { return handleViewer(e) } // the screenshot viewer keeps every key
    if renaming != nil { return false } // the tab's name field keeps every key
    if settingsEdit != nil { // a setting edited in place keeps its keys: ↵ saves it (its field), Esc puts it back
      if e.keyCode == 53 { settingsEdit = nil; return true }
      return false
    }
    if ticketDraft != nil { // the new ticket sheet keeps its keys: Esc closes it, ⌘↩ creates
      if e.keyCode == 53 { ticketDraft = nil; return true }
      if e.modifierFlags.contains(.command), e.keyCode == 36 || e.keyCode == 76 { submitNewTicket(); return true }
      return false
    }
    if remindDraft != nil { // the reminder line: ↵ sets it, Esc closes
      if e.keyCode == 53 { remindDraft = nil; return true }
      if e.keyCode == 36 || e.keyCode == 76 { confirmRemind(); return true }
      return false
    }
    if let d = launchDraft { // the context sheet keeps its keys: Esc closes it, ⌘↩ (or ↩ with nothing typed) launches
      if e.keyCode == 53 { launchDraft = nil; return true }
      if e.keyCode == 36 || e.keyCode == 76,
         e.modifierFlags.contains(.command) || d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { confirmLaunch(); return true }
      return false
    }
    if expandedCard != nil, e.keyCode == 53 { expandedCard = nil; return true } // a card read in full folds back
    if pilotDraft != nil { // the launch sheet keeps its keys: Esc closes it, ⌘↩ launches
      if e.keyCode == 53 { pilotDraft = nil; return true }
      if e.modifierFlags.contains(.command), e.keyCode == 36 || e.keyCode == 76 { launchPilot(); return true }
      return false
    }
    let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
    if mods == .command, let n = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8][Int(e.keyCode)] {
      switchTab(n); return true // ⌘1…⌘9 by key position, AZERTY included
    }
    // ⌘K: the palette, to go to or do anything. ⌘F is its alias where no ticket is in front: on a ticket ⌘F stays the
    // shared "Corriger" (TicketActions, the panel's key too). Open, it keeps the keys, ⌘↵ included.
    if mods == .command, e.charactersIgnoringModifiers == "k" || (e.charactersIgnoringModifiers == "f" && (paletteOpen || target == nil)) {
      togglePalette(); return true
    }
    if paletteOpen, handlePalette(e, mods) { return true }
    if gPending, e.keyCode == 53 { gPending = false; return true }
    if mods == .command, e.charactersIgnoringModifiers == "n" { openNewTicket(); return true }
    if mods == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "d" { openPilotSheet(); return true }
    if mods == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "l", target.map({ !$0.closed }) == true { openRemind(); return true }
    if mods == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "e", target.map({ !$0.closed }) == true { openWait(); return true }
    if mods == .command, e.charactersIgnoringModifiers == "j" { openAssistant(); return true }
    if mods == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "j" { newAssistant(); return true }
    if mods == [.command, .option], e.keyCode == 125 || e.keyCode == 126, onAssistant { stepAssistant(e.keyCode == 125 ? 1 : -1); return true }
    // ⌘↵ on the assistant: its card still waiting is applied (↵ alone sends the composer's message).
    // ⌘↵ / ⇧⌘⌫ answer what is in front of the dock on screen, whatever its kind: yes, no (⌘⌫ stays the ticket's
    // Ignorer). ⌘↑ / ⌘↓ bring another item forward, unless the composer has text, where they move the caret.
    // On a ticket's own page, the same keys answer the page's stack, across its agents.
    if let a = deciding, let w = front(a) {
      if mods == .command, e.keyCode == 36 || e.keyCode == 76 { accept(a, w); return true }
      if mods == [.command, .shift], e.keyCode == 51 { decline(a, w); return true }
      if mods == .command, e.keyCode == 125 || e.keyCode == 126, !paletteOpen, decidingList.count > 1,
         !composerFocused || (drafts[a] ?? "").isEmpty {
        stepDeciding(e.keyCode == 125 ? 1 : -1); return true
      }
    }
    if mods == .command, ["p", "l"].contains(e.charactersIgnoringModifiers) { focusSearch += 1; return true }
    if mods == .control || mods == [.control, .shift], e.keyCode == 48 { cyclePage(mods.contains(.shift) ? -1 : 1); return true }
    if mods == [.command, .shift], e.keyCode == 30 || e.keyCode == 33 { cyclePage(e.keyCode == 30 ? 1 : -1); return true } // ⌘⇧] ⌘⇧[
    if mods == .command, e.keyCode == 33 { back(); return true } // ⌘[
    if mods == [.command, .option], e.keyCode == 125 || e.keyCode == 126 { stepQueue(e.keyCode == 125 ? 1 : -1); return true } // ⌥⌘↓ ⌥⌘↑
    // ⌘Z takes the last state change back while its line shows, unless a text field has the keyboard.
    if mods == .command, e.charactersIgnoringModifiers == "z", toastAction != nil, !toastFailed {
      let typing = NSApp.keyWindow?.firstResponder is NSTextView
      guard !typing || (query.isEmpty && !composerFocused) else { return false }
      runToastAction()
      return true
    }
    // ⌘⌫ on a pilot or a draft (its page, or the row under the cursor) archives it.
    if mods == .command, e.keyCode == 51, let id = archivable {
      let typing = (NSApp.keyWindow?.firstResponder as? NSTextView).map { !$0.isFieldEditor } ?? false
      guard query.isEmpty, !typing else { return false }
      archive(id)
      return true
    }
    // ⌘⌫ ignores the ticket, but only with nothing typed: in the search or the composer it keeps erasing the line.
    if mods == .command, e.keyCode == 51 {
      let typing = (NSApp.keyWindow?.firstResponder as? NSTextView).map { !$0.isFieldEditor } ?? false
      guard query.isEmpty, !typing, let t = target, !t.closed else { return false }
      change("ignored", tr("→ Ignoré"))
      return true
    }
    // A text view with the keyboard (the composer) keeps its keys; the search field is a field editor and does not.
    if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, !tv.isFieldEditor { return false }
    guard !composerFocused, mods.isEmpty || mods == .shift else { return false }
    if !searchFocused, mods.isEmpty, handleV2(e) { return true }
    switch e.keyCode {
    case 125: move(1); return true // ↓
    case 126: move(-1); return true // ↑
    case 48 where searchFocused: // ⇥ completes, or offers the combinations on an empty search
      if suggesting { accept() } else if query.isEmpty { openPresets() }
      return true
    case 36, 76:
      if suggesting { accept() } else { primary() }
      return true
    case 53:
      if suggesting || !query.isEmpty { escape(); return true }
      if searchFocused { blurSearch += 1; return true }
      return false
    default: return false
    }
  }

  // MARK: search suggestions

  var suggestions: [Suggestion] {
    if presetsOpen { return SearchQuery.suggestions(for: "") }
    if !searchFocused || query.isEmpty || query == suggestDismissed { return [] }
    return Array(SearchQuery.suggestions(for: query, topics: topics).prefix(7))
  }

  var suggesting: Bool { !suggestions.isEmpty }

  func accept(_ s: Suggestion? = nil) {
    let list = suggestions
    guard let pick = s ?? (list.indices.contains(suggestIndex) ? list[suggestIndex] : nil) else { return }
    presetsOpen = false
    suggestIndex = 0
    query = pick.query
    focusSearch += 1
  }

  func openPresets() { suggestIndex = 0; presetsOpen = true }

  func queryChanged() {
    if presetsOpen && !query.isEmpty { presetsOpen = false }
    suggestIndex = 0
    if let first = flat.first, !flat.contains(where: { $0.topic.id == selectedTopic }) { select(first.topic) }
  }

  func remove(_ term: SearchQuery.Term) {
    let kept = query.split(whereSeparator: \.isWhitespace).filter { SearchQuery.parse(String($0)).terms.first != term }
    query = kept.joined(separator: " ") + (kept.isEmpty ? "" : " ")
  }

  // MARK: actions

  // crew://topic/<id>?do=open|analyse|fix|new-fix|agent&agent=<id>, from the ⌥Space panel. &request=1: the panel
  // opens it for a request, the agent asking (the oldest ask first) comes forward, else the agent given.
  // crew://pilot?query=<search>, from the panel's "Dépiler": the search, then the launch sheet on its tickets.
  func handle(url: URL) {
    if url.scheme == "crew", url.host == "new-ticket" { openNewTicket(); return } // the panel's ⌘N
    if url.scheme == "crew", url.host == "pilot" {
      let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value ?? ""
      Task {
        if topics.isEmpty { await refreshFeed() }
        query = q
        openPilotSheet()
      }
      return
    }
    guard url.scheme == "crew", url.host == "topic", let id = Int(url.lastPathComponent) else { return }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let action = items.first { $0.name == "do" }?.value ?? "open"
    let agentId = items.first { $0.name == "agent" }?.value.flatMap(Int.init)
    let request = items.first { $0.name == "request" }?.value == "1"
    Task {
      if !topics.contains(where: { $0.id == id }) { await refreshFeed() }
      if agents.isEmpty { await refreshAgents() }
      guard let t = topics.first(where: { $0.id == id }) else { flash(tr("#%d n’est pas dans l’inbox", id)); return }
      query = ""
      focus(t)
      // A pilot's ticket, from the panel: its pilot's page, whatever was asked.
      if let p = t.pilot, agent(p) != nil { pilotCursor = p; open(page: .pilot(p)); return }
      switch action {
      case "analyse": start("analyse")
      case "remind": openRemind()
      case "unremind": clearReminder()
      case "wait": openWait()
      case "chat": start("chat")
      case "new-fix": start("fix")
      case "fix":
        if let a = agents(of: id).filter({ $0.kind == "fix" && $0.status != "ended" }).first { await open(a.id); focusComposer += 1 }
        else { start("fix") }
      case "agent":
        if request, let a = askingAgent(of: id) { await open(a.id); focusComposer += 1 }
        else if let agentId, agents.contains(where: { $0.id == agentId }) { await open(agentId); focusComposer += 1 } else { primary() }
      default: primary()
      }
    }
  }

  // MARK: ticket status, as in the ⌥Space panel (ticket-action.sh, which also marks the ticket read)

  func change(_ action: String, _ label: String) {
    guard let t = topic else { return }
    if action == "done" || action == "ignored" {
      // The next ticket comes forward, so a run of closes stays on the keyboard.
      let f = flat
      if let i = f.firstIndex(where: { $0.topic.id == t.id }), let next = f.indices.contains(i + 1) ? f[i + 1] : (i > 0 ? f[i - 1] : nil) {
        select(next.topic)
      }
    }
    setState(t.id, action, label)
  }

  func seenAll() {
    let n = topics.filter { $0.unread && !$0.closed }.count
    flash(n > 1 ? tr("%d tickets marqués lus", n) : tr("%d ticket marqué lu", n))
    Task { _ = await runner.script(["seen-all"]); await refreshFeed() }
  }

  // The suggested next step of the selected ticket (the panel's card), done here.
  func next(_ action: NextStep.Action) {
    guard let t = topic else { return }
    switch action {
    case .goAgent(var id):
      // "Répondre dans Crew": the agent asking (the oldest ask first), which the feed's best agent may not be.
      if NextStep.answers(t, agent: id), let a = askingAgent(of: t.id) { id = a.id }
      if agents.contains(where: { $0.id == id }) { Task { await open(id); focusComposer += 1 } }
      else { adopt(id) }
    case .done: change("done", tr("→ Terminé"))
    case .openNotion: openNotion()
    case .analyse: start("analyse")
    case .reopen: change("triaged", tr("rouvert → À faire"))
    }
    _ = t
  }

  // An analyse or a fix asks first for the user's context on the ticket (kept, and given to every agent started on it);
  // ↵ on an empty one, or ⌘↵, launches. A free agent needs none: the user's first message is its context.
  func start(_ kind: String) {
    guard let t = topic else { return }
    guard kind == "chat" else {
      Task {
        await loadNote(t.id)
        launchDraft = LaunchDraft(topic: t.id, kind: kind, text: notes[t.id] ?? "")
      }
      return
    }
    startNow(kind, on: t)
  }

  func confirmLaunch() {
    guard let d = launchDraft, let t = topics.first(where: { $0.id == d.topic }) else { launchDraft = nil; return }
    launchDraft = nil
    let text = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
    Task {
      if text != (notes[d.topic] ?? "") { await saveNote(d.topic, text) }
      startNow(d.kind, on: t)
    }
  }

  // ⇧⌘L: one line, the when anywhere in it ("demain 10h …", "en prod : …"); the line it had, to change it.
  func openRemind() {
    guard let t = topic else { return }
    remindDraft = RemindDraft(topic: t.id, line: t.reminder.map { ReminderText.line($0) } ?? "")
  }

  // "J'attends quelqu'un…": the same line as a reminder, started with "j'attends " (ReminderText reads who and when).
  func openWait() {
    guard let t = topic else { return }
    if t.reminder?.kind == "wait" { openRemind(); return }
    remindDraft = RemindDraft(topic: t.id, line: tr("j’attends "))
  }

  func confirmRemind() {
    guard let d = remindDraft else { return }
    guard let r = d.parsed else { flash(tr("Quand ? ex. « demain 10h », « lundi », « en prod »")); return }
    remindDraft = nil
    Task {
      do {
        try await engine.setReminder(d.topic, kind: r.kind, dueAt: r.due, text: r.text)
        flash(tr("#%d · %@", d.topic, r.preview()))
        await refreshFeed()
      } catch { flash(error.localizedDescription) }
    }
  }

  func clearReminder() {
    guard let t = topic else { return }
    Task {
      do { try await engine.clearReminder(t.id); flash(tr("Rappel retiré")); await refreshFeed() } catch { flash(error.localizedDescription) }
    }
  }

  func loadNote(_ id: Int) async {
    if let text = try? await engine.note(id) { notes[id] = text }
  }
  func saveNote(_ id: Int, _ text: String) async {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    do { try await engine.setNote(id, t); notes[id] = t } catch { flash(error.localizedDescription) }
  }

  func startNow(_ kind: String, on t: Topic) {
    flash(kind == "fix" ? tr("Lancement du fix #%d…", t.id) : kind == "chat" ? tr("Discussion sur #%d…", t.id) : tr("Lancement de l’analyse #%d…", t.id))
    Task {
      do {
        let id = try await engine.start(topic: t.id, kind: kind)
        await refreshAgents()
        await open(id)
        if kind == "chat" { focusComposer += 1 }
        await refreshFeed()
      } catch { flash(error.localizedDescription) }
    }
  }

  func send(_ id: Int) {
    // Its worktree is not made yet: the message stays in the field, sent by the user once it is.
    if agent(id)?.status == "preparing" { flash(tr("Espace de travail en préparation : envoie dans un instant")); return }
    if let sendHook { sendHook(id); drafts[id] = nil; return }
    let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    drafts[id] = ""
    // A conversation with Crew gets the day's brief with it: the engine adds it once a day per conversation.
    let brief = agent(id)?.kind == "assistant" ? self.brief.text : nil
    Task { do { try await engine.send(id, text, brief: brief) } catch { drafts[id] = text; flash(error.localizedDescription) } }
  }

  func answer(_ id: Int, _ request: String, allow: Bool, message: String? = nil, input: [String: Any]? = nil, remember: Bool = false) {
    Task {
      do { try await engine.answer(id, request, allow: allow, message: message, input: input, remember: remember) }
      catch { fail(error.localizedDescription) }
    }
  }

  func stop(_ id: Int) {
    Task { do { try await engine.stop(id); await refreshAgents() } catch { flash(error.localizedDescription) } }
  }

  func openNotion() {
    guard let t = topic, let url = URL(string: t.url) else { return }
    NSWorkspace.shared.open(url)
  }

  func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

  func flash(_ s: String, undo: (() -> Void)? = nil) {
    toast = s
    toastFailed = false
    toastAction = undo.map { (tr("Annuler ⌘Z"), $0) }
    Task {
      try? await Task.sleep(for: .seconds(undo == nil ? 3 : 6))
      if toast == s, !toastFailed { toast = nil; toastAction = nil }
    }
  }

  func fail(_ s: String, retry: (() -> Void)? = nil) {
    toast = s
    toastFailed = true
    toastAction = retry.map { (tr("Réessayer"), $0) }
  }

  func dismissToast() { toast = nil; toastFailed = false; toastAction = nil }

  func runToastAction() {
    guard let a = toastAction else { return }
    dismissToast()
    a.run()
  }
}
