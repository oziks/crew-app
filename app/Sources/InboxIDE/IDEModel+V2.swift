import AppKit
import InboxCore
import InboxUI
import SwiftUI

// Inbox IDE 2: the rail's scopes, their lists, and the keys that move between them.
extension IDEModel {
  struct Item: Identifiable {
    var topic: Topic
    var line: String
    var reason: WaitReason?
    var working: Bool
    var wait: Waiting? = nil // the item in front of its agent's dock, when it waits on the user
    var waiting = 0 // and how many that agent holds
    var id: Int { topic.id }
  }
  struct ScopeSection: Identifiable {
    var title: String
    var rows: [Item]
    var dim = false // waiting on agents or people, not on the user
    var id: String { title }
  }

  // The agent asking the user something on a ticket, the oldest ask first: where opening it for a request lands.
  func askingAgent(of topic: Int) -> EngineAgent? { ScopeRules.asking(agents(of: topic)) }

  // A ticket opened for what asks the user (T'attend, ⌘K, the panel's request link): the agent asking comes forward.
  // Any other way back to its tab (⌃⇥, the bar) finds the sub-tab they left; a ticket already in front keeps its agent.
  func openTicket(_ id: Int, toRequest: Bool, after anchor: Page? = nil) {
    // A pilot's ticket opens as its pilot: its page is where it is talked to.
    if let p = topics.first(where: { $0.id == id })?.pilot, agent(p) != nil { pilotCursor = p; open(page: .pilot(p), after: anchor); return }
    if toRequest { aimAtRequest(id) }
    open(page: .ticket(id), after: anchor)
  }

  func aimAtRequest(_ id: Int) {
    if page != .ticket(id), let a = askingAgent(of: id) { pendingAgent[id] = a.id }
  }

  // The agent a ticket's row speaks for: one waiting on the user (a question, a card) first, else the latest at work.
  func lead(_ t: Topic) -> EngineAgent? {
    if let p = t.pilot { return agent(p) }
    if let waiting = askingAgent(of: t.id) { return waiting }
    let open = agents(of: t.id).filter { $0.status != "ended" }
    return open.max { ($0.lastSeq, $0.id) < ($1.lastSeq, $1.id) }
      ?? agents(of: t.id).max { $0.id < $1.id }
  }

  private var searched: [Topic] {
    let s = search
    return topics.filter { s.matches($0) }
  }

  func sections(for scope: Scope) -> [ScopeSection] {
    let list = searched
    switch scope {
    case .waiting:
      // À moi of the one rule (BallRules), grouped by why, most urgent first. The other columns are the board's rail.
      var mine: [(BallWhy, Item)] = []
      for t in list {
        guard let b = BallRules.of(t, agents: ballAgents, seen: seen) else { continue }
        if b.ball == .me {
          let reason = ScopeRules.reason(t, agents: ballAgents, seen: seen)
          let who = reason?.1 ?? lead(t)
          let line = reason.map { ScopeRules.line(t, reason: $0.0, agent: who) } ?? BallRules.line(t, why: b.why)
          var item = Item(topic: t, line: [.followUp, .reminder, .question].contains(b.why) ? BallRules.line(t, why: b.why, agents: ballAgents) : line,
                          reason: reason?.0, working: false)
          if let r = reason?.0, r == .request || r == .proposal, let who { item.wait = front(who.id); item.waiting = waiting(who.id).count }
          mine.append((b.why, item))
        }
      }
      let groups = Dictionary(grouping: mine, by: \.0)
      return groups.keys.sorted().map { w in
        ScopeSection(title: w.label, rows: groups[w]!.map(\.1).sorted { $0.topic.minutes < $1.topic.minutes })
      }
    case .prs:
      let items = list.filter { ScopeRules.inScope(.prs, $0) }
      let order = ["CI rouge", "Prêtes à merger", "En revue", "Brouillons"]
      let groups = Dictionary(grouping: items, by: ScopeRules.prGroup)
      return order.compactMap { g in
        groups[g].map { ts in ScopeSection(title: tr(g), rows: ts.map { row($0) }, dim: g == "Brouillons") }
      }
    case .new, .doing, .todo:
      let items = list.filter { ScopeRules.inScope(scope, $0) }.sorted { $0.minutes < $1.minutes }
      return items.isEmpty ? [] : [ScopeSection(title: scope.title, rows: items.map { row($0) })]
    case .later: // the production ones first (no date), then by date
      let items = list.filter { ScopeRules.inScope(.later, $0) }
      let byDate: (Topic, Topic) -> Bool = { ($0.reminder?.due ?? .distantFuture) < ($1.reminder?.due ?? .distantFuture) }
      let waits = items.filter { $0.reminder?.kind == "wait" }.sorted(by: byDate)
      let prod = items.filter { $0.reminder?.kind == "prod" }
      let dated = items.filter { $0.reminder?.kind == "date" }.sorted(by: byDate)
      return [ScopeSection(title: BallWhy.waitingOn.label, rows: waits.map { Item(topic: $0, line: BallRules.line($0, why: .waitingOn), working: false) }),
              ScopeSection(title: tr("Quand c’est en prod"), rows: prod.map { row($0) }), ScopeSection(title: tr("À une date"), rows: dated.map { row($0) })]
        .filter { !$0.rows.isEmpty }
    case .pilots:
      return []
    }
  }

  private func row(_ t: Topic) -> Item {
    Item(topic: t, line: ScopeRules.line(t, reason: nil, agent: lead(t)), working: ScopeRules.working(t, agents: agents))
  }

  var scopeSections: [ScopeSection] { sections(for: scope) }

  // The board's other columns (BallRules), beside À moi: each card with why it is there.
  func board(_ ball: Ball) -> [Item] {
    searched.compactMap { t -> (BallWhy, Item)? in
      guard let b = BallRules.of(t, agents: ballAgents, seen: seen), b.ball == ball else { return nil }
      return (b.why, Item(topic: t, line: BallRules.line(t, why: b.why, agents: ballAgents), working: b.ball == .agent))
    }
    .sorted { ($0.0, $0.1.topic.minutes) < ($1.0, $1.1.topic.minutes) }.map(\.1)
  }

  // The agents as the board reads them: each pilot speaks for its own ticket.
  var ballAgents: [EngineAgent] { BallRules.attach(agents, to: topics) }

  // The rail's badge: what waits on the user, else how many items the scope holds.
  func count(_ s: Scope) -> Int {
    switch s {
    case .pilots: return pilots.count
    case .waiting: return sections(for: .waiting).filter { !$0.dim }.reduce(0) { $0 + $1.rows.count }
    default: return topics.filter { ScopeRules.inScope(s, $0) }.count
    }
  }

  var scopeAgents: [EngineAgent] { scope == .pilots ? pilots : [] }

  // The rail and G: the space's tab, opened or brought to the front; the other tabs stay. Tickets' views (Non lus,
  // En cours, À faire) are one tab: picking one changes its view.
  func setScope(_ s: Scope) {
    if page != .space(s.space) { openSpace(s) }
    if s.isTickets, scope != s {
      scope = s
      ticketsView = s
      placeCursor()
    }
  }

  // A tab's ticket or agent still exists (a closed pilot's tab goes with it).
  func exists(_ p: Page) -> Bool {
    switch p {
    case .space, .settings, .network: return true
    case .ticket(let id): return topics.isEmpty || topics.contains { $0.id == id }
    case .pilot(let id): return agents.isEmpty || agent(id) != nil
    }
  }

  // A ticket's state as one colour, the rows' and tabs' dot: what waits on the user first, then work under way.
  func stateColor(_ id: Int) -> Color? {
    guard let t = topics.first(where: { $0.id == id }) else { return nil }
    switch ScopeRules.reason(t, agents: ballAgents, seen: seen)?.0 {
    case .request?, .proposal?: return Ink.blue // waits on the user: a state, in the accent
    case .reminder?: return Ink.amberDot
    case .failed?, .ciRed?: return Ink.red
    case .finished?, .merged?: return Ink.green
    case nil:
      if ScopeRules.working(t, agents: agents) { return Ink.cyan }
      // An agent at rest asks nothing: neutral grey, the blue stays for links and the accent.
      return agents(of: id).contains { $0.status != "ended" } ? Ink.muted : nil
    }
  }

  // Where an agent is, in one line (AgentWhere): what the user would ask with « tu en es où ? ».
  func whereIs(_ a: EngineAgent) -> AgentWhere {
    let prs = a.topicId.flatMap { id in topics.first { $0.id == id } }?.prs ?? []
    let ci = a.kind == "analyse" ? nil : prs.first { ($0.state == "open" || $0.state == nil) && $0.checks == "pending" }?.number
    return AgentWhere.of(status: a.status, pending: a.pending.count, proposal: a.openProposals.first?.headline,
                         unread: a.lastSeq > (seen[a.id] ?? 0), activity: activities[a.id].map(ActivityLine.label),
                         turn: a.turn, suite: a.suite, ciPR: ci)
  }

  // Its line's dot: the state colors, nothing else colored.
  func whereColor(_ w: AgentWhere) -> Color {
    switch w.tone {
    case .waits: return Ink.blue
    case .working: return Ink.cyan
    case .finished: return Ink.green
    case .failed: return Ink.red
    case .ci, .rest, .ended: return Ink.muted
    }
  }

  // The side column's next step on an agent: where it is (its Suite, the CI) rather than only since when.
  func withWhere(_ step: NextStep) -> NextStep {
    guard case .goAgent(let id) = step.action, let a = agent(id), let detail = whereIs(a).detail else { return step }
    var s = step
    s.subtitle = detail
    return s
  }

  // The ticket's branch, for its empty « Pull requests » row; kept when the engine cannot say.
  func loadBranch(_ topic: Int) async {
    guard let b = try? await engine.branch(topic) else { return }
    if branches[topic] != b { branches[topic] = b }
  }

  // An agent's state (AgentState): one piece of information, its kind apart; a finished turn not read yet is « fini »,
  // its dot says it is unread.
  func agentState(_ a: EngineAgent) -> AgentState { AgentState.of(a, seen: seen[a.id] ?? 0) }

  func stateLabel(_ a: EngineAgent) -> String { agentState(a).label }

  // Its dot, said the same way as its words: blue when it waits for the user, grey at rest, green for a finished turn
  // not read yet.
  func stateColor(_ a: EngineAgent) -> Color {
    switch agentState(a) {
    case .needsOk, .question: return Ink.blue
    case .finished: return Ink.green
    case .paused: return Ink.muted
    default: return AgentLook.color(a.status)
    }
  }

  // MARK: archiving

  // The pilot ⌘⌫ archives: the one on screen, or the row under the cursor in Pilotes.
  var archivable: Int? {
    switch page {
    case .pilot(let id): id // a pilot, a draft or an assistant conversation
    case .ticket, .settings, .network: nil
    case .space: scope == .pilots ? pilotCursor : nil
    }
  }

  // Out of the lists for good: its agent ends and its tab closes. One still at work is stopped first, on purpose.
  func archive(_ id: Int) {
    guard let a = agent(id), a.status != "ended" else { return }
    if a.kind == "assistant" { archiveConversation(id); return } // its session kept, reopened from « Archivées »
    let name = title(a)
    if a.status == "working" || a.status == "preparing" {
      fail(tr("« %@ » travaille encore : ⌘. pour l’arrêter, puis archive-le", name))
      return
    }
    closePage(.pilot(id))
    if selectedPilot == id { selectedPilot = nil }
    Task {
      do {
        try await engine.stop(id)
        await refreshAgents()
        flash(tr("« %@ » archivé", name))
      } catch { fail(tr("Archiver « %@ » a échoué : %@", name, error.localizedDescription)) }
    }
  }

  // MARK: the assistant

  // A ticket's state from a card, not the one in front: the same script as its ⌘D/⌘T.
  // Undone with ⌘Z while its line shows: the state it had before is put back.
  func setState(_ topicId: Int, _ state: String, _ label: String) {
    let before = topics.first { $0.id == topicId }?.state
    flash(tr("#%d %@", topicId, label), undo: before.flatMap { b in b == state ? nil : { [weak self] in self?.restore(topicId, b) } })
    Task {
      let r = await runner.script([state, "\(topicId)"])
      if r.status != 0 {
        fail(tr("#%d : « %@ » a échoué (voir ~/.notion-inbox/pane.log)", topicId, label)) { [weak self] in self?.setState(topicId, state, label) }
      }
      await refreshFeed()
    }
  }

  private func restore(_ topicId: Int, _ state: String) {
    Task {
      let r = await runner.script([state, "\(topicId)"])
      if r.status != 0 { fail(tr("#%d : l’annulation a échoué (voir ~/.notion-inbox/pane.log)", topicId)) } else { flash(tr("#%d remis comme avant", topicId)) }
      await refreshFeed()
    }
  }

  // What a number in an agent's words can open: a ticket of the inbox, or one of their PRs.
  var topicIds: Set<Int> { Set(topics.map(\.id)) }
  var prURLs: [Int: String] { Dictionary(topics.flatMap(\.prs).map { ($0.number, $0.url) }, uniquingKeysWith: { a, _ in a }) }

  // What waits on the user today, from the inbox alone (no model): the assistant's page opens on it.
  var brief: DailyBrief { DailyBrief.make(topics: topics, agents: ballAgents, seen: seen) }

  var onAssistant: Bool { isAssistant(page) }

  // A message for Crew, sent in its conversation (made if none), which comes in front.
  func askAssistant(_ text: String) {
    let brief = brief.text
    Task {
      do {
        let id = try await engine.assistant(brief: brief)
        try await engine.send(id, text, brief: brief)
        await refreshAgents()
        open(page: .pilot(id))
      } catch { flash(error.localizedDescription) }
    }
  }

  // ⌘J: the conversation the user last used (made if none), the composer ready.
  func openAssistant() {
    if let a = assistants.first {
      open(page: .pilot(a.id)); focusComposer += 1
    }
    let text = brief.text, asked = page
    Task {
      do {
        let id = try await engine.assistant(brief: text)
        await refreshAgents()
        // Only while the user is still where they asked from (or on the assistant): never pull them off a tab they went to since.
        guard page == asked || onAssistant else { return }
        if page != .pilot(id) { open(page: .pilot(id)) }
        focusComposer += 1
      } catch { flash(error.localizedDescription) }
    }
  }

  // A card applied: each action through the same calls as the ticket actions (ticket-action.sh, the engine), then
  // the assistant is told with the user's next message.
  // always: an autonomy card's "Toujours autoriser" (every agent) over its "Autoriser" (this agent).
  func applyProposal(_ agentId: Int, _ proposal: String, _ actions: [ProposedAction], always: Bool = false) {
    advance(agentId, from: proposal)
    Task {
      var failed: [String] = []
      var plays: [String] = [] // verify, fixci: what the proposing agent does now, said by Crew with the answer
      for a in actions {
        do {
          switch a.op {
          case "todo", "doing", "done", "ignored":
            let r = await runner.script([a.op == "todo" ? "triaged" : a.op, "\(a.topicId)"])
            if r.status != 0 { failed.append("#\(a.topicId)") }
          case "remind":
            let due = a.when == "prod" ? nil : a.when.flatMap { Reminder(kind: "date", dueAt: $0).due }
            try await engine.setReminder(a.topicId, kind: a.when == "prod" ? "prod" : "date", dueAt: due, text: a.text ?? "")
          case "unremind": try await engine.clearReminder(a.topicId)
          case "analyse": _ = try await engine.start(topic: a.topicId, kind: "analyse")
          case "remember": try await engine.instruct(a.text ?? "", scope: a.when ?? "global")
          case "build":
            // Its own agent, its own branch: the one that proposed it stays on its ticket.
            // The engine sends the brief once the worktree is ready: sent from here, it met "preparing" and was lost.
            _ = try await engine.start(topic: a.topicId, kind: "chat",
              message: "Do “\(a.title)”.\n\n\(a.text ?? "")\n\nWork on a branch of your own, in a worktree of the repository concerned: never change a repository's active branch.")
          case "fix": _ = try await engine.start(topic: a.topicId, kind: "fix", brief: a.text)
          // The engine writes it to Notion; its error (Notion past it, no access) is said here and in the transcript.
          case "notion_status":
            do { try await engine.setNotionStatus(a.topicId, status: a.text ?? "", role: a.when, agent: agentId) }
            catch { failed.append("#\(a.topicId) (\(error.localizedDescription))") }
          // The agent that proposed it plays it, in its own test browser.
          case "verify": plays.append("Go ahead: play this scenario in your test browser and show me the screenshots.\n\n\(a.text ?? "")")
          case "fixci": plays.append("Go ahead: fix the CI, push, then follow the CI until green.")
          // The engine does them with the answer: the user's login window, the session saved, the site allowed, the
          // agent told "Go ahead" with its own Suite.
          case "login", "logged", "autonomy", "next": break
          // The engine does them with the answer, in order: the Notion assignments, then the pilot and its link.
          case "assign", "pilot": break
          default: failed.append("#\(a.topicId)")
          }
        } catch { failed.append("#\(a.topicId)") }
      }
      do { try await engine.answerProposal(agentId, proposal, applied: true, then: plays.isEmpty ? nil : plays.joined(separator: "\n\n"), always: always) }
      catch { flash(error.localizedDescription) }
      if failed.isEmpty { flash(actions.count > 1 ? tr("Appliqué : %d actions", actions.count) : tr("Appliqué : %d action", actions.count)) } else { fail(tr("Échec sur %@", failed.joined(separator: ", "))) }
      await refreshFeed()
      await refreshAgents()
    }
  }

  // An item from elsewhere (the ticket's side column): its agent on screen, the item in front of its dock and, unless
  // asked otherwise, read in full there. No modal: it is decided where it lives.
  func openProposal(agent: Int, id: String, expand: Bool = true) {
    if let a = self.agent(agent), page != .ticket(a.topicId ?? -1) || shownTab != a.id { reveal(a) }
    focusedCard[agent] = id
    expandedCard = expand ? id : nil
  }

  // A ticket's title as cards name it, nil when the inbox does not have it.
  func topicTitle(_ id: Int) -> String? { id > 0 ? topics.first { $0.id == id }?.bareTitle : nil }

  // Everything an agent holds for the user, in the dock's order: its requests first (they hold the agent), then its
  // cards in the order they came. From its conversation, else from the engine's list (not loaded yet).
  func waiting(_ agentId: Int) -> [Waiting] {
    guard let items = transcripts[agentId]?.items else {
      let a = agent(agentId)
      return (a?.pending ?? []).map { Waiting(id: $0, kind: .permission, headline: tr("Demande en attente"), body: .permission(request: $0, tool: "", input: .null)) }
        + (a?.openProposals ?? []).reversed().map { p in
          Waiting(id: p.id, kind: .card(ProposedAction.kind(p.actions ?? [])), headline: p.headline ?? tr("Une carte"), body: .card(reason: p.reason ?? "", actions: p.actions ?? []))
        }
    }
    var requests: [Waiting] = [], cards: [Waiting] = []
    for item in items {
      switch item {
      case .permission(_, let r, let tool, _, let input, nil):
        requests.append(Waiting(id: r, kind: .permission, headline: Transcript.requestHeadline(tool, input), body: .permission(request: r, tool: tool, input: input)))
      case .question(_, let r, let questions, let input, nil):
        requests.append(Waiting(id: r, kind: .question, headline: questions.first?.question ?? tr("Question"), body: .question(request: r, questions: questions, input: input)))
      case .proposal(_, let p, let reason, let actions, nil):
        cards.append(Waiting(id: p, kind: .card(ProposedAction.kind(actions)), headline: ProposedAction.headline(actions, title: topicTitle) ?? reason, body: .card(reason: reason, actions: actions)))
      default: break
      }
    }
    return requests + cards
  }

  // The item in front of an agent's dock, the one ⌘↵ and ⇧⌘⌫ answer: the one the user brought forward, else the first.
  func front(_ agentId: Int) -> Waiting? {
    let list = waiting(agentId)
    return list.first { $0.id == focusedCard[agentId] } ?? list.first
  }

  // ⌘↑ / ⌘↓: the previous or next item to the front.
  func stepFront(_ agentId: Int, _ by: Int) {
    let list = waiting(agentId)
    guard list.count > 1, let i = list.firstIndex(where: { $0.id == front(agentId)?.id }) else { return }
    focusedCard[agentId] = list[(i + by + list.count) % list.count].id
    expandedCard = nil
  }

  // What a ticket's live agents hold for the user, agent after agent: the ticket page's stack, the docks' items.
  func ticketWaiting(_ topicId: Int) -> [(agent: Int, item: Waiting)] {
    agents(of: topicId).filter { $0.status != "ended" }.flatMap { a in waiting(a.id).map { (a.id, $0) } }
  }

  // The agent whose item is in front of the ticket page's stack: the one the user brought forward, else the first.
  func decider(_ topicId: Int) -> Int? {
    let ids = ticketWaiting(topicId).map(\.agent)
    if let a = ticketFront[topicId], ids.contains(a) { return a }
    return askingAgent(of: topicId)?.id ?? ids.first
  }

  // The agent ⌘↵ and ⇧⌘⌫ answer: the one on screen, or on a ticket's own page the one in front of its stack.
  var deciding: Int? {
    if let a = visibleAgent { return a }
    if case .ticket(let t) = page, shownTab == nil { return decider(t) }
    return nil
  }

  var decidingList: [(agent: Int, item: Waiting)] {
    if let a = visibleAgent { return waiting(a).map { (a, $0) } }
    if case .ticket(let t) = page, shownTab == nil { return ticketWaiting(t) }
    return []
  }

  // An item of the ticket page's stack brought to its front, in place: the page stays, no agent tab opens.
  func bringForward(topic: Int, agent: Int, id: String) {
    ticketFront[topic] = agent
    focusedCard[agent] = id
    expandedCard = nil
  }

  // ⌘↑ / ⌘↓ on what is on screen: an agent's dock, or the ticket page's stack across its agents.
  func stepDeciding(_ by: Int) {
    if let a = visibleAgent { stepFront(a, by); return }
    guard case .ticket(let t) = page, let a = decider(t), let w = front(a) else { return }
    let list = ticketWaiting(t)
    guard list.count > 1, let i = list.firstIndex(where: { $0.agent == a && $0.item.id == w.id }) else { return }
    let next = list[(i + by + list.count) % list.count]
    bringForward(topic: t, agent: next.agent, id: next.item.id)
  }

  // ⌘↵: the front item's yes. A question goes with the options picked (the first one by default).
  func accept(_ agentId: Int, _ w: Waiting) {
    switch w.body {
    case .permission(let r, _, _): advance(agentId, from: w.id); answer(agentId, r, allow: true)
    case .question(let r, let questions, let input):
      let picked = answers(r, questions)
      guard picked.count == questions.count else { return }
      advance(agentId, from: w.id)
      answer(agentId, r, allow: true, input: Transcript.answering(input, picked))
    case .card(_, let actions): applyProposal(agentId, w.id, actions)
    }
  }

  // ⇧⌘⌫: the front item's no, the same for the whole family. Refusing or skipping a request sends the user to the
  // composer, to say why or to answer in their words: no form in the card.
  func decline(_ agentId: Int, _ w: Waiting) {
    switch w.body {
    case .permission(let r, _, _):
      advance(agentId, from: w.id)
      answer(agentId, r, allow: false, message: "\(CrewConfig.userName(capital: true)) refuse ; il t’écrit pourquoi dans le chat.")
      focusComposer += 1
    case .question(let r, _, _):
      advance(agentId, from: w.id)
      answer(agentId, r, allow: false, message: "\(CrewConfig.userName(capital: true)) préfère répondre dans le chat.")
      focusComposer += 1
    case .card: ignoreProposal(agentId, w.id)
    }
  }

  // A question's answers as picked in its card: the typed one over the options, the first option until they pick.
  func answers(_ request: String, _ questions: [Question]) -> [String: String] {
    var out: [String: String] = [:]
    for (i, q) in questions.enumerated() {
      let typed = (questionOther[request]?[i] ?? "").trimmingCharacters(in: .whitespaces)
      let set = questionPicks[request]?[i] ?? (q.multiSelect ? [] : Set(q.options.prefix(1).map(\.label)))
      let chosen = q.options.map(\.label).filter { set.contains($0) }
      if !typed.isEmpty { out[q.question] = typed } else if !chosen.isEmpty { out[q.question] = chosen.joined(separator: ", ") }
    }
    return out
  }

  // An agent in its place: its ticket's page with its tab in front, or its own page.
  func reveal(_ a: EngineAgent) {
    if let t = a.topicId { open(page: .ticket(t)); show(a.id) } else { open(page: .pilot(a.id)) }
  }

  func ignoreProposal(_ agentId: Int, _ proposal: String) {
    advance(agentId, from: proposal)
    Task { do { try await engine.answerProposal(agentId, proposal, applied: false) } catch { flash(error.localizedDescription) } }
  }

  // Once an item is answered the next one comes to the front, as a triage moves on to the next item.
  private func advance(_ agentId: Int, from key: String) {
    let open = waiting(agentId).map(\.id)
    if let i = open.firstIndex(of: key) {
      let rest = open.enumerated().filter { $0.offset != i }.map(\.element)
      focusedCard[agentId] = rest.isEmpty ? nil : rest[min(i, rest.count - 1)]
    }
    if expandedCard == key { expandedCard = nil }
  }

  // The card in front in the conversation on screen, when the front item is a card.
  var pendingProposal: (agent: Int, id: String, actions: [ProposedAction])? {
    guard let id = visibleAgent, let w = front(id), case .card(_, let actions) = w.body else { return nil }
    return (id, w.id, actions)
  }

  // MARK: the window's tabs

  // A tab's assistant: it has no tab of its own, the bar's Crew pill stands for it.
  func isAssistant(_ p: Page) -> Bool { if case .pilot(let id) = p { return agent(id)?.kind == "assistant" }; return false }
  var onSpace: Bool { if case .space = page { return true }; return false }
  var onSettings: Bool { page == .settings }

  // ⌘, and the rail's gear: the settings' one tab, opened or brought to the front.
  func openSettings() { open(page: .settings) }
  var onNetwork: Bool { page == .network }
  func openNetwork() { open(page: .network) }

  // The tabs the bar draws, in their order: the ones still there, the assistant left to its pill.
  var tabPages: [Page] { pages.filter { exists($0) && !isAssistant($0) } }

  // Opens a tab, or brings it to the front: next to the one in front, after the tabs already opened from it (a
  // pilot's tickets, a space's tickets keep their order). A space's tab goes after the whole group in front.
  func open(page p: Page, after anchor: Page? = nil) {
    place(p, after: anchor)
    go(p)
  }

  // The tab added to the bar, where open(page:) puts it, without bringing it to the front (⌘↵ in the palette).
  func place(_ p: Page, after anchor: Page? = nil) {
    if !pages.contains(p), !isAssistant(p) {
      var a = anchor ?? page
      if case .space = p, let o = origins[a], pages.contains(o) { a = o }
      if let i = pages.firstIndex(of: a) {
        var j = i + 1
        while j < pages.count, opened(pages[j], from: a) { j += 1 }
        pages.insert(p, at: j)
      } else { pages.append(p) }
      if !p.isSpace, p != .settings { origins[p] = a }
      Page.save(pages); Page.saveOrigins(origins)
    }
  }

  // Opened from that tab: a ticket from a space or a pilot (its queue's tickets, even after a relaunch).
  func opened(_ q: Page, from a: Page) -> Bool {
    if origins[q] == a { return true }
    if case .ticket(let t) = q, case .pilot = a { return parentPilot(of: t).map { Page.pilot($0) } == a }
    return false
  }

  // A space's tab, opened next to the one in front or brought to the front, with its list as the user left it.
  func openSpace(_ s: Scope) { open(page: .space(s.space)) }

  // The rail's light: the space in front, else the one the tab in front was opened from, else where its ticket lives.
  var railSpace: Scope? {
    var p = page
    for _ in 0..<4 {
      switch p {
      case .space(let s): return s
      case .ticket(let id):
        if let o = origins[p] { p = o; continue }
        return topics.first { $0.id == id }.flatMap(home)?.space ?? scope.space
      case .pilot(let id):
        if isAssistant(p) { return nil }
        if let o = origins[p] { p = o; continue }
        return .pilots
      case .settings, .network: return nil // the gear (or the orbit) is lit instead
      }
    }
    return nil
  }

  // Brings a tab to the front. What was in front is marked read (the user has left it), a space keeps its list as it was.
  func go(_ p: Page) {
    // A ticket already in front stays on the agent the user is on (they may be typing to it): what asks shows in the
    // docks and on its sub-tab's count, never by switching under them.
    if case .ticket = p, p == page {
      if case .ticket(let id) = p, let a = pendingAgent.removeValue(forKey: id) { show(a) }
      return
    }
    switch page {
    case .ticket: if let id = shownTab { markSeen(id) }
    case .pilot(let id): markSeen(id)
    case .space(let s): spaces[s] = SpaceState(scope: scope, query: query, cursor: selectedTopic, pilotCursor: pilotCursor, peek: peek)
    case .settings: settingsEdit = nil
    case .network: break
    }
    if isAssistant(p), !isAssistant(page) { beforeAssistant = page }
    peek = false
    page = p
    if !isAssistant(p) { recentPages.removeAll { $0 == p }; recentPages.insert(p, at: 0) }
    switch p {
    case .ticket(let id):
      let left = lastSub[id]
      if let t = topics.first(where: { $0.id == id }) { select(t) } else { selectedPilot = nil; selectedTopic = id }
      if let a = pendingAgent.removeValue(forKey: id) { show(a) }
      else if left == 0 { showTicket() }
      else if let a = left, agent(a).map({ $0.topicId == id && $0.status != "ended" && !closedTabs.contains(a) }) == true { show(a) }
    case .pilot(let id): selectPilot(id)
    case .space(let s): selectedPilot = nil; restoreSpace(s)
    case .settings, .network: selectedPilot = nil
    }
  }

  // A space's list as the user left it: its view, its filter, its cursor and its peek; a new one on its first row.
  private func restoreSpace(_ s: Scope) {
    let st = spaces[s] ?? SpaceState(scope: s.isTickets ? ticketsView : s)
    scope = st.scope
    if st.scope.isTickets { ticketsView = st.scope }
    if query != st.query { query = st.query }
    if let c = st.pilotCursor { pilotCursor = c }
    placeCursor(preferring: st.cursor)
    peek = st.peek && selectedTopic != nil
  }

  // The cursor on a row of the list: the one asked for, else the one it is on, else the first.
  func placeCursor(preferring c: Int? = nil) {
    if scope == .pilots {
      if !scopeAgents.contains(where: { $0.id == pilotCursor }) { pilotCursor = scopeAgents.first?.id }
      return
    }
    let f = flat
    if let c, let t = f.first(where: { $0.topic.id == c })?.topic { if selectedTopic != c { select(t) }; return }
    if !f.contains(where: { $0.topic.id == selectedTopic }), let t = f.first?.topic { select(t) }
  }

  // ⌘W. Every tab can close: with none left, Crew (the assistant, behind the bar's pill) is in front. The assistant
  // has no tab: ⌘W on it goes back to the tab it was opened over, if any is left.
  func closePage(_ p: Page) {
    guard let i = pages.firstIndex(of: p), !isAssistant(p) else {
      if page == p, let b = beforeAssistant.flatMap({ pages.contains($0) ? $0 : nil }) ?? tabPages.first { go(b) }
      return
    }
    pages.remove(at: i)
    origins[p] = nil
    Page.save(pages); Page.saveOrigins(origins)
    if page == p || !pages.contains(page) && !isAssistant(page) {
      let rest = tabPages
      if rest.isEmpty { openAssistant() } else { go(rest.indices.contains(i) ? rest[i] : rest.last!) }
    }
    if case .space(let s) = p { spaces[s] = nil } // reopened, it starts afresh
  }

  // All of them gone: Crew in front, as when the last one closes.
  func closeAllPages() {
    pages = []
    origins = [:]
    Page.save(pages); Page.saveOrigins(origins)
    spaces = [:]
    beforeAssistant = nil
    openAssistant()
  }

  func closeOtherPages(_ p: Page) {
    pages = [p]
    origins = origins.filter { $0.key == p }
    Page.save(pages); Page.saveOrigins(origins)
    if page != p { go(p) }
  }

  // Drag and drop: the dragged tab takes the place of the one under it.
  func movePage(_ p: Page, to target: Page) {
    guard p != target, let from = pages.firstIndex(of: p), let to = pages.firstIndex(of: target) else { return }
    pages.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
    Page.save(pages)
  }

  // A tab's name, for the hidden tabs' menu.
  func pageTitle(_ p: Page) -> String {
    switch p {
    case .space(let s): return s.isTickets ? "Tickets" : s.title
    case .ticket(let id): return "#\(id)  " + (topics.first { $0.id == id }?.bareTitle ?? "")
    case .pilot(let id): return agent(id).map { title($0) } ?? ""
    case .settings: return tr("Réglages")
    case .network: return "Network"
    }
  }

  // ⌃⇥: the next tab, round the bar (from the assistant, the first one).
  func cyclePage(_ d: Int) {
    let all = tabPages
    guard !all.isEmpty else { return }
    guard let i = all.firstIndex(of: page) else { go(all[d > 0 ? 0 : all.count - 1]); return }
    go(all[(i + d + all.count) % all.count])
  }

  // ⌘[ and Esc: from a ticket its pilot when a pilot runs it, else the space it was opened from.
  func back() {
    if case .ticket(let t) = page, let p = parentPilot(of: t) { open(page: .pilot(p)); return }
    if isAssistant(page), let b = beforeAssistant, pages.contains(b) { go(b); return }
    if !onSpace { openSpace(railSpace ?? .waiting) }
  }

  // From a pilot's ticket to the one before or after it in the queue, in the same tab: walking a queue of 20
  // keeps one tab, not twenty. A ticket already open in its own tab is brought to the front instead.
  func stepQueue(_ d: Int) {
    guard case .ticket(let id) = page, let pilot = parentPilot(of: id) else { return }
    let items = queues[pilot]?.waves.flatMap(\.items) ?? []
    guard let i = items.firstIndex(where: { $0.topicId == id }), items.indices.contains(i + d) else { return }
    stepQueue(to: items[i + d])
  }
  func stepQueue(to item: PilotItem) {
    guard topics.contains(where: { $0.id == item.topicId }) else { flash(tr("#%d n’est plus dans l’inbox", item.topicId)); return }
    let target = Page.ticket(item.topicId)
    let current = page
    if !pages.contains(target), let i = pages.firstIndex(of: current), case .ticket = current {
      pages[i] = target
      origins[target] = origins.removeValue(forKey: current)
      Page.save(pages); Page.saveOrigins(origins)
    }
    openQueued(item)
  }

  func parentPilot(of topic: Int) -> Int? {
    agents(of: topic).filter { $0.parentId != nil }.max { $0.id < $1.id }?.parentId
  }

  // A ticket opened from elsewhere (a new ticket, a link, a launch): its tab, the rail on the space it lives in.
  func focus(_ t: Topic) {
    let fresh = !pages.contains(.ticket(t.id))
    open(page: .ticket(t.id))
    if fresh { origins[.ticket(t.id)] = nil; Page.saveOrigins(origins) }
  }

  func focusPilot(_ id: Int) {
    open(page: .pilot(id))
  }

  // The space's table: J / K move a cursor, ↵ opens its row in a tab, Espace shows it beside the table.
  func moveCursor(_ d: Int) {
    if scope == .pilots {
      let list = scopeAgents
      guard !list.isEmpty else { return }
      let i = list.firstIndex { $0.id == pilotCursor } ?? -1
      pilotCursor = list[max(0, min(list.count - 1, i + d))].id
      return
    }
    let f = flat
    guard !f.isEmpty else { return }
    let i = f.firstIndex { $0.topic.id == selectedTopic } ?? -1
    select(f[max(0, min(f.count - 1, i + d))].topic)
  }

  func openCursor() {
    if scope == .pilots {
      if let id = pilotCursor { open(page: .pilot(id)) }
    } else if let id = selectedTopic, flat.contains(where: { $0.topic.id == id }) {
      openTicket(id, toRequest: scope == .waiting)
    }
  }

  // Leaving what was shown: the user has read it, up to its last event. Marked on leaving, not on opening, so a finished
  // turn stays in T'attend while they read it.
  func leave(for next: Int?) {
    guard let cur = selectedPilot ?? shownTab, cur != next else { return }
    markSeen(cur)
  }

  // The space a ticket lives in: T'attend when it waits for the user, else the first view that lists it.
  func home(_ t: Topic) -> Scope? {
    BallRules.of(t, agents: ballAgents, seen: seen)?.ball == .me ? .waiting
      : [Scope.new, .doing, .todo, .prs, .later].first { ScopeRules.inScope($0, t) }
  }

  func markSeen(_ id: Int) {
    guard let seq = agent(id)?.lastSeq, seen[id] != seq else { return }
    seen[id] = seq
    saveSeen()
  }

  func saveSeen() {
    Store.defaults.set(Dictionary(uniqueKeysWithValues: seen.map { (String($0), $1) }), forKey: "seenSeq")
  }

  // Keys, when nothing is typed: G then a scope's letter, J / K, ↵ and Espace on the table, / to filter, Esc back.
  func handleV2(_ e: NSEvent) -> Bool {
    if onSpace {
      switch e.keyCode {
      case 36, 76: openCursor(); return true
      case 49: if scope != .pilots, selectedTopic != nil { peek.toggle() }; return true
      case 53 where peek: peek = false; return true
      default: break
      }
    } else if e.keyCode == 53 { back(); return true }
    else if e.keyCode == 49, case .ticket(let t) = page, !ShotGallery.scoped(shots[t] ?? [], agent: shownTab).isEmpty { // Espace: Quick Look
      openViewer(topic: t, id: shotHover, agent: shownTab); return true // an agent's tab: its own screenshots
    }
    guard let c = e.charactersIgnoringModifiers?.lowercased().first else { return false }
    if gPending {
      gPending = false
      if c == "t" { setScope(ticketsView); return true }
      if let s = Scope.allCases.first(where: { $0.key == c }) { setScope(s); return true }
      return false
    }
    switch c {
    case "g": gPending = true; return true
    case "j" where onSpace: moveCursor(1); return true
    case "k" where onSpace: moveCursor(-1); return true
    case "/" where onSpace: focusSearch += 1; return true
    default: return false
    }
  }
}

// A tab of the window: a space's list, a ticket or a pilot (or a tickets drafter), or the settings, kept across
// launches. Each space at most once: Tickets' three views are one tab; the settings too.
enum Page: Hashable {
  case space(Scope), ticket(Int), pilot(Int), settings, network

  var key: String {
    switch self {
    case .space(let s): "s" + (s.isTickets ? "tickets" : s.rawValue)
    case .ticket(let id): "t\(id)"
    case .pilot(let id): "p\(id)"
    case .settings: "settings"
    case .network: "network"
    }
  }
  init?(key: String) {
    if key == "settings" { self = .settings; return }
    if key == "network" { self = .network; return }
    let rest = String(key.dropFirst())
    switch key.first {
    case "s": guard let s = rest == "tickets" ? .new : Scope(rawValue: rest) else { return nil }; self = .space(s.space)
    case "t": guard let id = Int(rest) else { return nil }; self = .ticket(id)
    case "p": guard let id = Int(rest) else { return nil }; self = .pilot(id)
    default: return nil
    }
  }
  var isSpace: Bool { if case .space = self { return true }; return false }

  // The saved tabs. Before space tabs, the space's page was always there, first: a list without one gets T'attend in
  // front, so nobody loses the home tab. Pinning is gone: the pinned tabs are already in the list, its key goes.
  static func restore(_ d: UserDefaults = Store.defaults) -> [Page] {
    var list: [Page] = []
    for p in (d.stringArray(forKey: "openPages") ?? []).compactMap(Page.init(key:)) where !list.contains(p) { list.append(p) }
    d.removeObject(forKey: "pinnedPages")
    // Once only: afterwards the user may close every space tab, and an empty list means Crew in front.
    if !d.bool(forKey: "spaceTabs") {
      if !list.contains(where: \.isSpace) { list.insert(.space(.waiting), at: 0); save(list, d) }
      d.set(true, forKey: "spaceTabs")
    }
    return list
  }
  // The tabs the bar has room for, in their order: the first ones, and the one in front even when it is further
  // along (it takes the last slot). The rest go behind the chevron.
  static func fitting(_ pages: [Page], front: Page?, slots: Int) -> (shown: [Page], hidden: [Page]) {
    let n = max(1, slots)
    guard pages.count > n else { return (pages, []) }
    var shown = Array(pages.prefix(n))
    if let front, pages.contains(front), !shown.contains(front) { shown[n - 1] = front }
    return (shown, pages.filter { !shown.contains($0) })
  }
  static func save(_ pages: [Page], _ d: UserDefaults = Store.defaults) { d.set(pages.map(\.key), forKey: "openPages") }
  // Which tab each one was opened from: where a ticket lands next to its space, and the rail's light.
  static func restoreOrigins(_ d: UserDefaults = Store.defaults) -> [Page: Page] {
    let raw = d.dictionary(forKey: "pageOrigins") as? [String: String] ?? [:]
    return Dictionary(raw.compactMap { k, v in Page(key: k).flatMap { a in Page(key: v).map { (a, $0) } } }, uniquingKeysWith: { a, _ in a })
  }
  static func saveOrigins(_ o: [Page: Page], _ d: UserDefaults = Store.defaults) {
    d.set(Dictionary(uniqueKeysWithValues: o.map { ($0.key.key, $0.value.key) }), forKey: "pageOrigins")
  }
}

// A space's list as the user left it, kept while another tab is in front.
struct SpaceState {
  var scope: Scope
  var query = ""
  var cursor: Int?
  var pilotCursor: Int?
  var peek = false
}

// The app's own defaults. The selftest keeps its own (tabs, read marks), never Crew's.
enum Store {
  static let defaults: UserDefaults = {
    let demo = Demo.scene != nil
    guard CommandLine.arguments.contains("--selftest") || demo else { return .standard }
    // The demo's own suite (`--demo`), apart from the selftest's and from Crew's.
    let name = demo ? "local.notion-inbox.ide2.demo" : "local.notion-inbox.ide2.selftest"
    guard let d = UserDefaults(suiteName: name) else { return .standard }
    d.removePersistentDomain(forName: name) // every selftest starts from a first launch, never from the last run's tabs
    if demo { MainActor.assumeIsolated { Demo.prepare(d) } }
    return d
  }()
}

extension Scope {
  var isTickets: Bool { self == .new || self == .doing || self == .todo }
  // The space it belongs to: Tickets' three views are one.
  var space: Scope { isTickets ? .new : self }
}


// What waits on the user in an agent, one item of its dock.
struct Waiting: Identifiable {
  enum Kind: Equatable { case permission, question, card(ProposedAction.Kind) }
  enum Body {
    case permission(request: String, tool: String, input: JSONValue)
    case question(request: String, questions: [Question], input: JSONValue)
    case card(reason: String, actions: [ProposedAction])
  }
  var id: String
  var kind: Kind
  var headline: String
  var body: Body
}
