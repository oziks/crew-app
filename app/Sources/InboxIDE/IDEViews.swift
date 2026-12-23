import AppKit
import InboxCore
import InboxUI
import SwiftUI

// Layout of the canvas mock (IDE.dc.html): the inbox on the left, agent tabs in the middle, the ticket on the right.

enum AgentLook {
  static func kind(_ k: String) -> String { AgentKind.label(k) }
  static func color(_ status: String?) -> Color {
    switch status {
    case "input": return Ink.amberDot
    case "failed": return Ink.red
    case "working", "preparing": return Ink.cyan
    case "open": return Ink.blueLight
    default: return Ink.faint.opacity(0.5)
    }
  }
  static func label(_ status: String?) -> String { AgentState.of(status: status).label }
}

// An agent's kind (fix, analyse, pilote, discussion) as a small muted badge, apart from its state.
struct KindBadge: View {
  var kind: String
  var body: some View { Pill { Text(AgentLook.kind(kind)) }.fixedSize() }
}

// MARK: top bar

struct TopBar: View {
  @Bindable var model: IDEModel

  // What a double click on a title bar does, as set in System Settings (Desktop & Dock): zoom (the default), minimize,
  // or nothing. Zooming again puts the window back.
  static func titleBarDoubleClick() {
    guard let window = NSApp.keyWindow else { return }
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "Minimize": window.miniaturize(nil)
    case "None": break
    default: window.zoom(nil)
    }
  }
  var body: some View {
    HStack(spacing: 12) {
      Color.clear.frame(width: 64) // the window's traffic lights
      if let p = model.selectedPilot.flatMap({ model.agent($0) }) {
        Text(model.title(p)).fontWeight(.semibold).foregroundStyle(Ink.bright).lineLimit(1)
        if let info = p.pilot { Text(tr("pilote · %d sur %d", info.done, info.total)).foregroundStyle(Ink.faint) }
      } else if let t = model.topic {
        Text(t.bareTitle).fontWeight(.semibold).foregroundStyle(Ink.bright).lineLimit(1)
        Text(verbatim: "#\(t.id)").font(.mono(11.5)).foregroundStyle(Ink.faint)
      } else {
        Text("Inbox").fontWeight(.semibold).foregroundStyle(Ink.bright)
      }
      Spacer()
      if let toast = model.toast {
        Text(toast).font(.system(size: 12)).foregroundStyle(Ink.soft).transition(.opacity)
      }
      if let week = model.usage?.sevenDay { UsageGauge(label: tr("7 j"), window: week) }
      if let hours = model.usage?.fiveHour { UsageGauge(label: tr("5 h"), window: hours) }
      if !model.connected { // said only when it is wrong
        HStack(spacing: 6) {
          Circle().fill(Ink.red).frame(width: 6, height: 6)
          Text(tr("Moteur hors ligne")).foregroundStyle(Ink.red)
        }
      }
    }
    .font(.system(size: 12.5))
    .padding(.horizontal, 14)
    .frame(height: 30) // a plain title bar's height, as in Rex or Terminal
    .background(Ink.side)
    .contentShape(Rectangle())
    .gesture(WindowDragGesture()) // the bar moves the window, as a title bar does
    .onTapGesture(count: 2) { TopBar.titleBarDoubleClick() }
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
    .animation(.easeOut(duration: 0.15), value: model.toast)
  }
}

// MARK: sidebar

// MARK: main pane

// A middle click (the wheel) on the view, as browsers close a tab with it.
extension View {
  func onMiddleClick(_ action: @escaping () -> Void) -> some View { overlay(MiddleClick(action: action)) }
}

struct MiddleClick: NSViewRepresentable {
  var action: () -> Void
  final class Catcher: NSView {
    var action: () -> Void = {}
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { action() } else { super.otherMouseUp(with: e) } }
    override func hitTest(_ point: NSPoint) -> NSView? {
      // Only middle clicks stop here; every other click goes through to the tab.
      NSApp.currentEvent?.type == .otherMouseDown || NSApp.currentEvent?.type == .otherMouseUp ? super.hitTest(point) : nil
    }
  }
  func makeNSView(context: Context) -> Catcher { let v = Catcher(); v.action = action; return v }
  func updateNSView(_ v: Catcher, context: Context) { v.action = action }
}

// A ticket's own page: what it is. Title and facts, what its agents hold for the user (the dock's stack, all agents
// together), the summary, its agents (the ended ones folded), the ways to start one, its history. What the user can do
// to the ticket itself (status, reminder, context, PRs) is the side column's.
struct NoAgent: View {
  @Bindable var model: IDEModel
  @State private var showEnded = false
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        if let t = model.topic {
          let agents = model.agents(of: t.id)
          let live = agents.filter { $0.status != "ended" }
          let ended = agents.filter { $0.status == "ended" }
          VStack(alignment: .leading, spacing: 10) {
            Text(t.bareTitle).font(.system(size: 20, weight: .semibold)).tracking(-0.3).foregroundStyle(Ink.bright)
              .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            TicketMeta(model: model, topic: t, cwd: nil, bare: true)
          }
          let stack = model.ticketWaiting(t.id)
          if !stack.isEmpty {
            let a = model.decider(t.id)
            DecisionStack(model: model, list: stack, front: a.flatMap { id in model.front(id).map { (id, $0) } }) { agent, w in
              withAnimation(.easeOut(duration: 0.15)) { model.bringForward(topic: t.id, agent: agent, id: w.id) }
            }
          }
          SummaryCard(summary: model.summaries[t.id], unread: t.unread)
            .task(id: t.id) { for await s in Summaries.watch(t.id) { model.summaries[t.id] = s } }
          if let b = model.badge(t), let rex = b.rexId {
            section(tr("Agent dans Rex")) {
              StartRow(symbol: "arrow.down.circle", title: tr("Reprendre l’agent %@ dans l’IDE", AgentLook.kind(b.kind)),
                       detail: b.status == "working" ? tr("Il travaille encore dans Rex : attends qu’il t’attende.")
                         : tr("Sa conversation suit, et l’IDE le fait tourner à partir de maintenant."),
                       key: "↵", primary: true) { model.adopt(rex) }
                .disabled(b.status == "working").opacity(b.status == "working" ? 0.5 : 1)
            }
          }
          // What the agents saw, before who they are: in view without scrolling.
          ShotGalleryView(model: model, topic: t.id, size: .page)
          if agents.isEmpty {
            section(tr("Lancer un agent")) {
              StartRow(symbol: "bubble.left", title: tr("Discussion"), detail: tr("Pose ta question : il ne fait rien avant ton message."),
                       key: "⇧⌘N", primary: false, anchor: "Agent libre") { model.start("chat") }
              StartRow(symbol: "magnifyingglass", title: tr("Analyser"), detail: tr("Lecture seule : il lit le ticket et le code, puis propose un plan."),
                       key: "⇧⌘A", primary: false, anchor: "Analyser") { model.start("analyse") }
              StartRow(symbol: "hammer", title: tr("Corriger"), detail: tr("Branche, fix, test et PR, avec ton accord à chaque écriture."),
                       key: "⇧⌘F", primary: true, anchor: "Corriger") { model.start("fix") }
            }
          } else {
            // The ticket's one list of agents: the live ones, then the ended ones folded in a line. Starting another
            // is a line under it.
            VStack(alignment: .leading, spacing: 4) {
              Text(tr("Agents")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted).padding(.leading, 8).padding(.bottom, 4)
              ForEach(live) { a in agentRow(a) }
              if !ended.isEmpty {
                if showEnded { ForEach(ended) { a in agentRow(a) } }
                Button { withAnimation(.easeOut(duration: 0.15)) { showEnded.toggle() } } label: {
                  HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.faint)
                      .rotationEffect(.degrees(showEnded ? 90 : 0)).frame(width: 7)
                    Text(showEnded ? tr("Masquer les agents terminés") : ended.count == 1 ? tr("1 agent terminé") : tr("%d agents terminés", ended.count))
                      .font(.system(size: 12.5)).foregroundStyle(Ink.muted)
                    Spacer()
                  }
                  .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(HoverRow())
              }
              HStack(spacing: 6) {
                Text(tr("Lancer")).font(.system(size: 12)).foregroundStyle(Ink.faint).padding(.trailing, 2)
                GhostButton(title: tr("Discussion"), key: "⇧⌘N") { model.start("chat") }
                GhostButton(title: tr("Analyser"), key: "⇧⌘A") { model.start("analyse") }
                GhostButton(title: tr("Corriger"), key: "⇧⌘F") { model.start("fix") }
              }
              .padding(.leading, 8).padding(.top, 10)
            }
            .padding(.horizontal, -8)
          }
          // The history, each notification under the step that set it off; one an agent set off is a step of its own,
          // named after the agent, and opens its conversation at that moment.
          let notion = Activity.of(t, agents: false)
          let placed = Notice.place(model.notices[t.id] ?? [], in: notion)
          let history = (notion + placed.own.map { n in
            Activity(id: "n\(n.id)", date: n.date, kind: "notification",
                     headline: n.agentId.flatMap { id in model.agent(id).map { tr("Notifié · %@", model.title($0)) } } ?? tr("Notifié"),
                     body: n.said(on: t.id))
          }).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
          if !history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              Text(tr("Historique")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
              VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(history.enumerated()), id: \.element.id) { i, a in
                  let own = placed.own.first { "n\($0.id)" == a.id }
                  ActivityRow(item: a, last: i == history.count - 1, marks: own.map { [$0] } ?? placed.under[a.id] ?? []) {
                    if let ag = a.agent { model.next(.goAgent(ag.id)) }
                    else if let n = own, let ag = n.agentId { model.showMoment(agent: ag, seq: n.seq) }
                  }
                }
              }
            }
            .task(id: t.id) { await model.loadNotices(t.id) }
          }
        } else {
          Text(tr("Choisis un ticket à gauche")).foregroundStyle(Ink.muted)
        }
      }
      .frame(maxWidth: 600, alignment: .leading)
      .padding(.horizontal, 32).padding(.vertical, 40)
      .frame(maxWidth: .infinity)
    }
    .scrollIndicators(.never)
  }

  // An agent: its state's dot, its name, kind and state, how long ago; a click opens its tab. A bare row on the
  // page's grid, its hover spilling into the margin.
  private func agentRow(_ a: EngineAgent) -> some View {
    Button { Task { await model.open(a.id) } } label: {
      HStack(spacing: 10) {
        let w = model.whereIs(a)
        Circle().fill(model.whereColor(w)).frame(width: 7, height: 7)
        Text(model.title(a)).font(.system(size: 13, weight: .medium)).foregroundStyle(a.status == "ended" ? Ink.muted : Ink.bright).lineLimit(1)
          .layoutPriority(1)
        // Where it is, in one line: its state, then what it means now (its Suite, the CI, what it does).
        WhereText(where: w).help(AgentLook.kind(a.kind) + " · " + w.said)
        Spacer(minLength: 8)
        Text(Clock.ago(Clock.parse(a.statusAt ?? a.startedAt))).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 8).frame(height: 30)
      .contentShape(Rectangle())
    }
    .buttonStyle(HoverRow())
  }

  private func section<C: View>(_ title: String, @ViewBuilder _ rows: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
      VStack(spacing: 0) { rows() }
        .padding(4)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.line))
    }
  }
}

// Where an agent is, as words: its state, then what it means now, muted. AgentWhere's look in the ticket's agents list
// (its band above the conversation is CalmBand's, with the same words).
struct WhereText: View {
  var `where`: AgentWhere
  var body: some View {
    (Text(self.where.head).foregroundColor(Ink.text) + Text(self.where.detail.map { " · " + $0 } ?? "").foregroundColor(Ink.muted))
      .font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
  }
}

extension AgentWhere {
  var said: String { head + (detail.map { " · " + $0 } ?? "") }
}

// One way to start: icon, what it does in a line, its shortcut. The recommended one carries the accent on its icon.
struct StartRow: View {
  var symbol: String
  var title: String
  var detail: String
  var key: String
  var primary: Bool
  var anchor: String? = nil // the demo's id for the row, stable across languages (the title by default)
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: symbol).font(.system(size: 13, weight: .medium))
          .foregroundStyle(primary ? Ink.onAccent : Ink.muted)
          .frame(width: 30, height: 30)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(primary ? Ink.blue : Ink.fill))
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.bright)
          Text(detail).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
        }
        Spacer(minLength: 8)
        Kbd(key)
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(HoverRow())
    .demoAnchor("start-\(anchor ?? title)")
  }
}

struct HoverRow: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration) }
  struct Inner: View {
    var configuration: Configuration
    @State private var hover = false
    var body: some View {
      configuration.label
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(configuration.isPressed ? Ink.fillStrong : hover ? Ink.highlight : .clear))
        .onHover { hover = $0 }
    }
  }
}

struct ActionButton: View {
  var title: String
  var key: String? = nil
  var primary: Bool
  var tint: Color = Ink.blue // a primary's colour: a card's kind, else the accent
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        Text(title).font(.system(size: 12, weight: .semibold))
        if let key { Text(key).font(.system(size: 11)).opacity(primary ? 0.75 : 0.55) }
      }
      .foregroundStyle(primary ? Ink.onAccent : Ink.bright)
      .padding(.horizontal, 12).frame(height: 30)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(primary ? tint : Ink.fillStrong))
      .brightness(hover ? 0.05 : 0)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}

// MARK: transcript

// Arriving on an agent lands at the bottom of its conversation; new messages follow while the user stays there,
// and leave them alone once they have scrolled up to read.
struct TranscriptView: View {
  @Bindable var model: IDEModel
  var agentId: Int
  @State private var follow = true
  @State private var shown = 15 // the last messages only, laid out for real: older ones come as you scroll up
  @State private var ready: Bool
  @State private var lit: Int? // the block « Voir dans l'échange » landed on, washed for a moment
  @State private var lastInView = true // the user's last message on screen: no need to pin it above

  // A conversation already in memory shows on the first frame, at its bottom (defaultScrollAnchor): no hidden frame.
  init(model: IDEModel, agentId: Int) {
    self.model = model
    self.agentId = agentId
    _ready = State(initialValue: model.transcripts[agentId] != nil)
  }
  var body: some View {
    let loaded = model.transcripts[agentId] != nil
    // Requests still waiting for the user are pinned above the composer (DecisionDock), not lost up in the history.
    let raw = (model.transcripts[agentId]?.items ?? []).filter { item in
      if item.waiting { return false }
      if case .proposal(_, _, _, _, nil) = item { return false } // a card still open is in the dock, not here too
      return true
    }
    let all = TranscriptItem.calm(model.agent(agentId)?.kind == "assistant" ? TranscriptItem.forAssistant(raw) : raw)
    let items = all.suffix(shown)
    // The user's last message, pinned at the top once scrolled out of view: clicked, the conversation goes back to it.
    let last = all.last { if case .user = $0 { return true }; return false }
    ScrollViewReader { proxy in
     VStack(spacing: 0) {
      if let last, case .user(_, let said) = last, !lastInView, ready {
        LastSaid(text: said) { Task { await land(on: last.id, all: all, proxy: proxy, anchor: .top) } }
          .transition(.move(edge: .top).combined(with: .opacity))
      }
      ScrollView {
        // A plain stack, not a lazy one: a lazy list guesses the height of rows it has not drawn, so landing at the
        // bottom ended on blank space until a scroll drew them. 15 rows draw at once (markdown and code are cached).
        VStack(alignment: .leading, spacing: 14) {
          if all.count > items.count {
            Button { shown += 80 } label: {
              Text(tr("Voir les %d messages précédents", all.count - items.count)).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Ink.blueLight).frame(maxWidth: .infinity).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.fill))
            }
            .buttonStyle(.plain)
          }
          let blocks = TranscriptItem.blocks(Array(items))
          // Each notification this agent set off, after the block it was about (its seq): where it went, when.
          let marks = Dictionary(grouping: (model.agentNotices[agentId] ?? []).filter { !$0.echo }) { n in
            blocks.last { $0.id <= (n.seq ?? 0) }?.id ?? -1
          }
          ForEach(Array(blocks.enumerated()), id: \.element.id) { i, block in
            // Tool calls in a row read as one list: tight together, the usual gap around the group.
            let follows = i > 0 && block.isTool && blocks[i - 1].isTool
            Group {
              switch block {
              case .item(let item): ItemView(model: model, agentId: agentId, item: item).equatable()
              case .tools(let tools): ToolGroup(tools: tools, root: model.agent(agentId)?.cwd, reveal: lit == block.id)
              }
            }
            .id(block.id).padding(.top, follows ? -12 : 0)
            .onScrollVisibilityChange(threshold: 0.2) { seen in
              if block.id == last?.id { withAnimation(.easeOut(duration: 0.15)) { lastInView = seen } }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.highlight).padding(-8).opacity(lit == block.id ? 1 : 0))
            if let ms = marks[block.id] {
              HStack(spacing: 6) { ForEach(ms) { NoticeMark(notice: $0) } }.padding(.top, -6)
            }
          }
        }
        .frame(maxWidth: IDEModel.measure)
        // Bottom room past the fade of the mask below, so the last line is never under it.
        .padding(.top, 20).padding(.bottom, 34).padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        // The true bottom, padding included: scrolling to it shows the last item whole.
        Color.clear.frame(height: 1).id("end")
      }
      .defaultScrollAnchor(.bottom)
      // A ticket's number in the text opens its tab; other links (PRs) open in the browser.
      .environment(\.openURL, OpenURLAction { url in
        if let t = InboxLinks.topic(url) { model.open(page: .ticket(t)); return .handled }
        return .systemAction
      })
      // The text fades out at the edges (above the composer, under the tabs) instead of being cut.
      .mask {
        VStack(spacing: 0) {
          LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
          Color.black
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
        }
      }
      .opacity(ready ? 1 : 0)
      .overlay { if !loaded { ProgressView().controlSize(.small) } }
      // Following stops when the user scrolls up, not when the layout moves; while it follows, every growth (a message
      // streaming in, a tool's result, a screenshot, the decision dock) brings the bottom back in view (Follow).
      .onScrollGeometryChange(for: ScrollSpot.self) { g in
        ScrollSpot(offset: g.contentOffset.y, content: g.contentSize.height, container: g.containerSize.height)
      } action: { old, new in
        guard ready else { return }
        let next = Follow.next(old, new, following: follow)
        follow = next.follow
        if next.scroll { proxy.scrollTo("end", anchor: .bottom) }
        if next.older { older(proxy, total: all.count, first: items.first?.id) }
      }
      // Near the top, once the user scrolled up: the next older messages come in, the view stays where it is. Not while
      // following: a short transcript sits near the top at its bottom, and the anchoring jump would read as a scroll up.
      .onScrollGeometryChange(for: Bool.self) { g in g.contentOffset.y < 400 } action: { _, nearTop in
        if nearTop, !follow { older(proxy, total: all.count, first: items.first?.id) }
      }
      .onChange(of: all.count) { if follow { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) } } }
      .onAppear { if ready { IDEModel.landed = (agentId, Date()) } }
      .task(id: agentId) { await model.loadAgentNotices(agentId) }
      // « Voir dans l'échange » from the gallery: the moment of the screenshot, centred and washed, following off.
      .task(id: (model.jump[agentId] ?? 0) * 2 + (ready ? 1 : 0)) {
        guard ready, let seq = model.jump[agentId] else { return }
        model.jump[agentId] = nil
        await land(on: seq, all: all, proxy: proxy, anchor: .center)
      }
      .onChange(of: loaded, initial: true) { _, isLoaded in
        guard isLoaded, !ready else { return }
        // Shown once laid out at the bottom: one landing, no visible jumps.
        Task { @MainActor in
          proxy.scrollTo("end", anchor: .bottom)
          try? await Task.sleep(for: .milliseconds(16))
          proxy.scrollTo("end", anchor: .bottom)
          ready = true
          IDEModel.landed = (agentId, Date())
        }
      }
     }
     // No last message (a new agent) or a pinned one that is gone: on screen until told otherwise.
     .onChange(of: last?.id) { lastInView = true }
    }
    .id(agentId) // another agent starts over: its own 40 last messages, at its bottom
  }

  // Back to a moment of the conversation (a screenshot's, the user's last message): loaded if it was not, scrolled to,
  // washed for a moment; following stops.
  func land(on seq: Int, all: [TranscriptItem], proxy: ScrollViewProxy, anchor: UnitPoint) async {
    guard let i = all.lastIndex(where: { $0.id <= seq }) else { return }
    follow = false
    shown = max(shown, all.count - i + 2)
    try? await Task.sleep(for: .milliseconds(80))
    let block = TranscriptItem.blocks(Array(all.suffix(shown))).last { $0.id <= all[i].id }?.id ?? all[i].id
    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(block, anchor: anchor) }
    withAnimation(.easeOut(duration: 0.2)) { lit = block }
    try? await Task.sleep(for: .seconds(1.6))
    withAnimation(.easeOut(duration: 0.6)) { lit = nil }
  }

  // 30 more of the older messages, anchored on the first one shown.
  func older(_ proxy: ScrollViewProxy, total: Int, first anchor: TranscriptItem.ID?) {
    guard ready, total > shown else { return }
    shown += 30
    if let anchor { DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) } }
  }
}


// The user's last message, pinned above the conversation while it is scrolled out of view: one line, their own bubble's
// look; clicked, back to it.
struct LastSaid: View {
  var text: String
  var go: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: go) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.up").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.faint)
        Text(tr("Toi")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
        Text(verbatim: text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 12.5)).foregroundStyle(Ink.text)
          .lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12).frame(height: 32)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? Ink.highlight : Ink.fill))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(tr("Revenir à ton dernier message"))
    .frame(maxWidth: IDEModel.measure).padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 2)
    .frame(maxWidth: .infinity)
  }
}

// Redrawn only when its own item changes (not on every change of the model): the model is a plain reference here.
struct ItemView: View, Equatable {
  let model: IDEModel
  var agentId: Int
  var item: TranscriptItem
  static func == (a: ItemView, b: ItemView) -> Bool { a.agentId == b.agentId && a.item == b.item }
  var body: some View {
    switch item {
    case .user(_, let text):
      HStack {
        Spacer(minLength: 120)
        Text(text).font(.system(size: 13)).textSelection(.enabled)
          .padding(.horizontal, 13).padding(.vertical, 9)
          .background(UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, bottomTrailingRadius: 4, topTrailingRadius: 12).fill(Ink.fill))
      }
    case .text(_, let text):
      // A turn's closing Fait / En cours / Suite lines read as one compact block under the prose.
      if let trio = TurnSummary.parse(text) {
        VStack(alignment: .leading, spacing: 10) {
          if !trio.body.isEmpty { MarkdownView(InboxLinks.link(trio.body, topics: model.topicIds, prs: model.prURLs), size: 14) }
          TurnSummaryBlock(model: model, summary: trio)
        }
      } else {
        MarkdownView(InboxLinks.link(text, topics: model.topicIds, prs: model.prURLs), size: 14)
          .demoAnchor("text-\(text.prefix(12))")
      }
    case .tool(_, let id, let name, let summary, let state, let output):
      if name == "Bash" {
        BashRow(command: model.transcripts[agentId]?.commands[id] ?? summary, state: state, output: output)
      } else {
        ToolRow(name: name, summary: summary, state: state, output: output, root: model.agent(agentId)?.cwd)
      }
    case .permission(_, let request, let tool, _, let input, let resolved):
      // Waiting, it is in the dock; answered, one line here.
      if let resolved {
        let why = model.transcripts[agentId]?.reasons[request]
        DecisionTrace(kind: .permission, headline: Transcript.requestHeadline(tool, input), verdict: resolved ? tr("Autorisé") : tr("Refusé"),
                      yes: resolved, help: why.map { tr("Demandé à toi : %@", $0) } ?? "", opens: RequestDetail.needed(tool, input)) {
          RequestDetail(tool: tool, input: input)
        }
      }
    case .question(_, _, let questions, _, let resolved):
      if let resolved {
        DecisionTrace(kind: .question, headline: questions.first?.question ?? tr("Question"), verdict: resolved ? tr("Répondu") : tr("Dans le chat"), yes: resolved) { EmptyView() }
      }
    case .result(_, let ok, _, let seconds) where assistant:
      // The assistant's turns end quietly, under the answer: a signature, not a rule across the page.
      HStack(spacing: 5) {
        Text(ok ? tr("Tour terminé") : tr("Tour interrompu")).foregroundStyle(ok ? Ink.faint : Ink.red)
        if let seconds { Text(tr("· %d s", Int(seconds.rounded()))) }
      }
      .font(.system(size: 11)).foregroundStyle(Ink.faint)
    case .result(_, let ok, let turns, let seconds):
      HStack(spacing: 6) {
        Rectangle().fill(Ink.line).frame(height: 1)
        Text(ok ? tr("Tour terminé") : tr("Tour interrompu")).foregroundStyle(ok ? Ink.faint : Ink.red)
        if let turns { Text(turns == 1 ? tr("· 1 étape") : tr("· %d étapes", turns)).foregroundStyle(Ink.faint) }
        if let seconds { Text(tr("· %d s", Int(seconds.rounded()))).foregroundStyle(Ink.faint) }
        Rectangle().fill(Ink.line).frame(height: 1)
      }
      .font(.system(size: 11))
    case .note(_, let text) where assistant:
      // What it read, as a trace above its answer, lined up with the prose.
      HStack(spacing: 6) { Icon(.eye, size: 12, line: 1.5); Text(text) }
        .font(.system(size: 11.5)).foregroundStyle(Ink.faint)
    case .note(_, let text):
      HStack(spacing: 6) {
        Rectangle().fill(Ink.line).frame(height: 1)
        Image(systemName: "info.circle").foregroundStyle(Ink.faint)
        Text(text).foregroundStyle(Ink.faint).fixedSize()
        Rectangle().fill(Ink.line).frame(height: 1)
      }
      .font(.system(size: 11.5))
    case .failure(_, let message):
      Text(message).font(.system(size: 12)).foregroundStyle(Ink.red).textSelection(.enabled)
    case .report(_, let title, let text):
      ReportCard(title: title, text: text)
    case .tickets(_, let groups):
      TicketBoard(model: model, groups: groups)
    case .pilotStarted(_, let id, let name):
      PilotStartedCard(model: model, pilotId: id, name: name)
    case .shots(_, let paths):
      Screenshots(paths: paths) { path in model.openViewer(agent: agentId, path: path) }
    case .proposal(_, _, let reason, let actions, let applied):
      if let applied {
        DecisionTrace(kind: .card(ProposedAction.kind(actions)), headline: ProposedAction.headline(actions, title: model.topicTitle) ?? reason,
                      verdict: applied ? tr("Appliqué") : tr("Ignoré"), yes: applied, help: reason) { EmptyView() }
      }
    }
  }

  var assistant: Bool { model.agent(agentId)?.kind == "assistant" }

  static func markdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
  }
}

// Screenshots from an agent's test browser, under the call that took them: at most as wide as the conversation and
// 360 pt high, a hairline around; a click opens the app's one viewer (Gallery.swift) on it, within its agent's screenshots.
// Read from the agent's output dir, never from the events.
struct Screenshots: View {
  var paths: [String]
  var open: (String) -> Void
  static let cache = NSCache<NSString, NSImage>()
  static func image(_ path: String) -> NSImage? {
    if let i = cache.object(forKey: path as NSString) { return i }
    guard let i = NSImage(contentsOfFile: path) else { return nil }
    cache.setObject(i, forKey: path as NSString)
    return i
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(paths, id: \.self) { path in
        if let img = Self.image(path) {
          Button { open(path) } label: {
            let k = min(1, IDEModel.measure / max(img.size.width, 1), 360 / max(img.size.height, 1))
            Image(nsImage: img).resizable().frame(width: img.size.width * k, height: img.size.height * k)
              .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
              .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.line))
          }
          .buttonStyle(.plain)
          .help(tr("Voir en grand"))
        } else {
          Text(tr("Capture introuvable : %@", (path as NSString).lastPathComponent)).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        }
      }
    }
    .demoAnchor("shots")
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct ToolRow: View {
  var name: String
  var summary: String
  var state: ToolState
  var output: String
  var root: String? = nil // the agent's worktree: paths under it are shown relative
  @State private var open = false
  @State private var hover = false

  // Paths in the worktree relative to it, the rest from ~, so the useful end (the file, the command) fits.
  static func shorten(_ s: String, root: String?) -> String {
    var out = s
    if let root, !root.isEmpty { out = out.replacingOccurrences(of: root.hasSuffix("/") ? root : root + "/", with: "") }
    return out.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { if !output.isEmpty { open.toggle() } } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.faint)
            .rotationEffect(.degrees(open ? 90 : 0))
          Text(Transcript.toolName(name)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.bright)
          // Files keep their name (cut at the head), commands their start (cut at the tail).
          Text(Self.shorten(summary, root: root)).font(.mono(12)).foregroundStyle(Ink.muted).lineLimit(1)
            .truncationMode(["Read", "Write", "Edit", "MultiEdit", "NotebookEdit"].contains(name) ? .head : .tail)
          Spacer(minLength: 8)
          // Success is the normal case: no mark. Running spins, a failure says so.
          switch state {
          case .running: ProgressView().controlSize(.mini)
          case .ok: EmptyView()
          case .failed: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.red)
          }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ScrollView {
          Text(Colorize.code(output, language: Highlight.language(nil, output))).font(.mono(11)).foregroundStyle(Ink.soft).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(maxHeight: 420)
        .background(Ink.side)
      }
    }
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(open || hover ? Ink.fill : .clear))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .onHover { hover = $0 }
    .demoAnchor("tool-\(name)-\(summary)")
    .padding(.horizontal, -10) // bare rows: the text lines up with the prose, the hover fill spills into the margin
  }
}

// Everything that waits on the user (a permission, a question, an agent's card) is this card: raised, outlined in its
// kind's colour while it waits, flat once answered. Its head says the kind; its buttons are ActionButtons, the
// primary first.
struct Card<Content: View>: View {
  var stroke: Color = Ink.line
  var accent: Color? = nil // waiting on the user: raised, outlined in this colour
  var spacing: CGFloat = 10
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: spacing) { content }
      .padding(.horizontal, 16).padding(.vertical, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent == nil ? Ink.bg : Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(accent.map { $0.opacity(0.5) } ?? stroke))
      .shadow(color: .black.opacity(accent == nil ? 0 : 0.06), radius: 6, y: 2)
  }
}

// A waiting card's first line: its kind's mark and name, and on the right where it stands in the stack.
struct CardHead<Mark: View>: View {
  var label: String
  var color: Color
  var trailing: String? = nil
  var by: AgentLink? = nil // who asks, a link to its sub-tab
  @ViewBuilder var mark: Mark
  var body: some View {
    HStack(spacing: 7) {
      mark
      Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
      Spacer()
      if let by { by }
      else if let trailing { Text(trailing).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Ink.faint) }
    }
  }
}

// "Proposé par <agent>" on a card: a click brings that agent's sub-tab to the front, as the app's other inline links.
struct AgentLink: View {
  var text: String
  var go: () -> Void
  init?(_ model: IDEModel, _ agentId: Int, verb: String = tr("Proposé par")) {
    guard let a = model.agent(agentId) else { return nil }
    text = "\(verb) \(model.title(a))"
    go = { model.reveal(a) }
  }
  var body: some View {
    Button(action: go) {
      Text(text).font(.system(size: 11.5)).foregroundStyle(Ink.blueLight).lineLimit(1)
    }
    .buttonStyle(.plain)
    .pointerStyle(.link)
    .help(tr("Aller à son onglet"))
  }
}

// A waiting card's title: what is asked, or what applying it does.
struct CardTitle: View {
  var text: String
  var full = true
  var body: some View {
    Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.bright)
      .lineLimit(full ? nil : 2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
  }
}

// A permission in front of the dock. Its title is what Autoriser lets the agent do, then why it was asked, the full
// request when the title does not hold it, and the family's buttons: yes (⌘↵), no (⇧⌘⌫: the user says why in the
// composer, no field here), then Toujours autoriser when this kind can be learnt.
struct PermissionCard: View {
  var tool: String
  var input: JSONValue
  var why: String? = nil // why it was not let through on its own
  var learn: String? = nil // the rule "toujours autoriser ici" would keep, when this kind can be learnt
  var allow: () -> Void
  var refuse: () -> Void
  var always: () -> Void = {}
  var by: AgentLink? = nil // on a ticket's page, where its agents' requests mix: who asks
  var body: some View {
    Card(accent: Ink.blue, spacing: 0) {
      CardHead(label: WaitLook.label(.permission), color: WaitLook.color(.permission), by: by) { WaitLook.mark(.permission, size: 18) }
      CardTitle(text: Transcript.requestHeadline(tool, input)).padding(.top, 9)
      if let why {
        Text(tr("Demandé à toi : %@", why)).font(.system(size: 12.5)).foregroundStyle(Ink.muted).padding(.top, 4)
      }
      if RequestDetail.needed(tool, input) {
        RequestDetail(tool: tool, input: input)
          .padding(.horizontal, 11).padding(.vertical, 9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.side))
          .padding(.top, 10)
      }
      HStack(spacing: 8) {
        ActionButton(title: Self.verb(tool), key: "⌘↵", primary: true, action: allow)
        ActionButton(title: tr("Refuser"), key: "⇧⌘⌫", primary: false, action: refuse)
          .help(tr("L’agent est arrêté sur cette demande ; écris-lui pourquoi dans le chat"))
        if let learn {
          ActionButton(title: tr("Toujours autoriser"), primary: false, action: always)
            .help(tr("Retenu : « %@ » passera sans te le demander. Tu l’oublies dans Réglages (⌘,).", learn))
        }
        Spacer()
      }
      .padding(.top, 12)
    }
  }

  // Its yes, a verb and its object as on every card: « Autoriser la commande », « Approuver le plan ».
  static func verb(_ tool: String) -> String {
    switch tool {
    case "Bash": return tr("Autoriser la commande")
    case "Edit", "MultiEdit", "Write", "NotebookEdit": return tr("Autoriser la modification")
    case "ExitPlanMode": return tr("Approuver le plan")
    case "WebFetch", "WebSearch": return tr("Autoriser l’accès web")
    default: return tr("Autoriser l’outil")
    }
  }

  static func title(_ tool: String) -> String {
    switch tool {
    case "Bash": return tr("L’agent veut lancer une commande")
    case "Edit", "MultiEdit", "Write", "NotebookEdit": return tr("L’agent veut modifier un fichier")
    case "ExitPlanMode": return tr("L’agent propose son plan : l’approuver le laisse sortir de la lecture seule")
    case "WebFetch", "WebSearch": return tr("L’agent veut aller sur le web")
    default: return tr("L’agent veut utiliser %@", tool.hasPrefix("mcp__") ? tool.split(separator: "__").dropFirst().joined(separator: " · ") : tool)
    }
  }
}

// What a request asks, in full: the plan to approve, the command, the file change, or the call's arguments.
struct RequestDetail: View {
  var tool: String
  var input: JSONValue
  @State private var full = false // past the first lines of a long file

  // Shown under the title only when the title does not already say it all (a one-line command, a URL, a search).
  static func needed(_ tool: String, _ input: JSONValue) -> Bool {
    switch tool {
    case "Bash": let c = input["command"]?.string ?? ""; return c.contains("\n") || c.count > 90
    case "WebFetch", "WebSearch": return false
    default: return true
    }
  }

  var body: some View {
    if tool == "ExitPlanMode", let plan = input["plan"]?.string {
      MarkdownView(plan, size: 12.5)
    } else if tool == "Bash", let command = input["command"]?.string {
      Text(Colorize.code(command, language: "bash")).font(.mono(12)).textSelection(.enabled)
    } else if let change = Self.change(tool, input) {
      // The first 40 lines, the rest on demand: no scroll view inside the conversation's.
      let lines = change.text.split(separator: "\n", omittingEmptySubsequences: false)
      let shown = full || lines.count <= 44 ? change.text : lines.prefix(40).joined(separator: "\n")
      VStack(alignment: .leading, spacing: 8) {
        Text(Colorize.code(shown, language: change.language)).font(.mono(11.5)).textSelection(.enabled)
        if lines.count > 44 {
          Button(full ? tr("Réduire") : tr("Voir les %d lignes suivantes", lines.count - 40)) { full.toggle() }
            .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Ink.blueLight)
        }
      }
    } else if ["Read", "Glob", "Grep", "WebFetch", "WebSearch"].contains(tool) {
      Text(Transcript.summary(tool, input)).font(.mono(12)).textSelection(.enabled)
    } else {
      Text(Self.arguments(input)).font(.mono(12)).textSelection(.enabled)
    }
  }

  // A file change to approve: the edit as a diff, a new file as its content.
  static func change(_ tool: String, _ input: JSONValue) -> (text: String, language: String?)? {
    guard let path = input["file_path"]?.string else { return nil }
    let name = (path as NSString).abbreviatingWithTildeInPath
    func diff(_ old: String, _ new: String) -> String {
      old.components(separatedBy: "\n").map { "-" + $0 }.joined(separator: "\n") + "\n"
        + new.components(separatedBy: "\n").map { "+" + $0 }.joined(separator: "\n")
    }
    switch tool {
    case "Edit":
      guard let old = input["old_string"]?.string, let new = input["new_string"]?.string else { return nil }
      return ("--- \(name)\n" + diff(old, new), "diff")
    case "MultiEdit":
      guard case .array(let edits)? = input["edits"] else { return nil }
      let parts = edits.compactMap { e -> String? in
        guard let o = e["old_string"]?.string, let n = e["new_string"]?.string else { return nil }
        return "@@\n" + diff(o, n)
      }
      return ("--- \(name)\n" + parts.joined(separator: "\n"), "diff")
    case "Write":
      return ("// \(name)\n" + (input["content"]?.string ?? ""), Highlight.language((path as NSString).pathExtension, ""))
    default: return nil
    }
  }

  static func arguments(_ input: JSONValue) -> String {
    guard case .object(let o) = input, !o.isEmpty else { return tr("sans argument") }
    return o.keys.sorted().map { k -> String in
      let v = o[k]!
      let text: String
      switch v {
      case .string(let s): text = s
      case .number(let n): text = n == n.rounded() ? String(Int(n)) : String(n)
      case .bool(let b): text = b ? tr("oui") : tr("non")
      default:
        let data = try? JSONSerialization.data(withJSONObject: v.any, options: [.fragmentsAllowed, .sortedKeys])
        text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
      }
      return "\(k) : \(text)"
    }.joined(separator: "\n")
  }

}

// A question in front of the dock: the question as its title, the agent's options (its first one, its
// recommendation, picked), then Répondre (⌘↵) and Répondre dans le chat (⇧⌘⌫) for an answer in their own words.
struct QuestionCard: View {
  @Bindable var model: IDEModel
  var request: String
  var questions: [Question]
  var send: () -> Void
  var skip: () -> Void

  var body: some View {
    let ready = model.answers(request, questions).count == questions.count
    Card(accent: Ink.faint, spacing: 0) {
      ForEach(Array(questions.enumerated()), id: \.offset) { qi, q in
        CardHead(label: q.header.isEmpty ? WaitLook.label(.question) : tr("Question · %@", q.header), color: WaitLook.color(.question)) {
          WaitLook.mark(.question, size: 18)
        }
        .padding(.top, qi == 0 ? 0 : 14)
        CardTitle(text: q.question).padding(.top, 9).padding(.bottom, 8)
        VStack(spacing: 6) {
          ForEach(Array(q.options.enumerated()), id: \.offset) { oi, o in
            let set = model.questionPicks[request]?[qi] ?? (q.multiSelect ? [] : Set(q.options.prefix(1).map(\.label)))
            let on = set.contains(o.label)
            HStack(alignment: .top, spacing: 10) {
              Text(verbatim: "\(oi + 1)").font(.mono(11, .medium)).foregroundStyle(Ink.faint).padding(.top, 1)
              VStack(alignment: .leading, spacing: 2) {
                Text(o.label).font(.system(size: 12.5, weight: .semibold))
                if !o.description.isEmpty { Text(o.description).font(.system(size: 11.5)).foregroundStyle(Ink.muted) }
              }
              Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Ink.selTop : Ink.fill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Ink.selStroke : .clear))
            .contentShape(Rectangle())
            .onTapGesture {
              var next = set
              if q.multiSelect { if on { next.remove(o.label) } else { next.insert(o.label) } } else { next = [o.label] }
              model.questionPicks[request, default: [:]][qi] = next
            }
          }
        }
      }
      HStack(spacing: 8) {
        ActionButton(title: tr("Répondre"), key: "⌘↵", primary: true, tint: Ink.blue, action: send)
          .disabled(!ready).opacity(ready ? 1 : 0.5)
        ActionButton(title: tr("Répondre dans le chat"), key: "⇧⌘⌫", primary: false, action: skip)
        Spacer()
      }
      .padding(.top, 12)
    }
  }
}

struct Composer: View {
  @Bindable var model: IDEModel
  var agentId: Int
  @State private var focused = false
  @State private var height: CGFloat = 20
  var body: some View {
    let working = model.agent(agentId)?.status == "working"
    let preparing = model.agent(agentId)?.status == "preparing"
    let draft = Binding(get: { model.drafts[agentId] ?? "" }, set: { model.drafts[agentId] = $0 })
    VStack(alignment: .leading, spacing: 8) {
      // Its worktree is being made (a first agent on the ticket checks out the repo): write now, send once it is ready.
      if preparing {
        HStack(spacing: 7) {
          ProgressView().controlSize(.mini)
          Text(tr("Prépare l’espace de travail du ticket… écris déjà, tu enverras dès qu’il est prêt"))
        }
        .font(.system(size: 11.5)).foregroundStyle(Ink.muted)
      }
      ZStack(alignment: .topLeading) {
        if draft.wrappedValue.isEmpty {
          let kind = model.agent(agentId)?.kind
          let who = kind == "pilot" ? tr("au pilote") : kind == "assistant" ? tr("à l’assistant : ta journée, un ticket, un rangement") : tr("à l’agent")
          Text(working ? tr("Écris %@… il le lira après son tour en cours", who) : tr("Écris %@…", who))
            .font(.system(size: 13.5)).foregroundStyle(Ink.faint).allowsHitTesting(false)
        }
        ComposerText(text: draft, height: $height, focused: $focused, focusToken: model.focusComposer,
                     send: { model.send(agentId) }, leave: { model.focusSearch += 1 })
          .frame(height: height)
      }
      .frame(minHeight: 36, alignment: .topLeading)
      .demoAnchor("composer")
      .onChange(of: focused) { model.composerFocused = focused }
      .onDisappear { if focused { model.composerFocused = false } } // its tab closed while it had the keyboard
      // The keys, only while it is focused and empty: the hint when it helps, out of the way once writing.
      if focused && draft.wrappedValue.isEmpty {
        HStack(spacing: 6) {
          Kbd("↵"); Text(tr("envoyer"))
          Kbd("⇧↵"); Text(tr("ligne"))
          Kbd("esc"); Text(tr("liste"))
        }
        .font(.system(size: 11)).foregroundStyle(Ink.faint)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.raised)
      .shadow(color: .black.opacity(focused ? 0.06 : 0), radius: 10, y: 4))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(focused ? Ink.blue.opacity(0.45) : Ink.line))
    .help(model.agent(agentId).map { a in [model.title(a), AgentLook.kind(a.kind), model.transcripts[agentId]?.model].compactMap { $0 }.joined(separator: " · ") } ?? "")
    .frame(maxWidth: IDEModel.measure)
    .padding(.horizontal, 24).padding(.bottom, 14)
    .frame(maxWidth: .infinity)
  }
}

// The composer's text: a real NSTextView, so it wraps, takes pasted lines and grows from one line to ten before it
// scrolls. ↵ sends, ⇧↵ or ⌥↵ adds a line, esc goes back to the list.
struct ComposerText: NSViewRepresentable {
  @Binding var text: String
  @Binding var height: CGFloat
  @Binding var focused: Bool
  var focusToken: Int
  var send: () -> Void
  var leave: () -> Void

  static let font = NSFont.systemFont(ofSize: 13.5)
  static let maxLines: CGFloat = 22

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  // Says when it takes and leaves the keyboard (the delegate only hears of the first edit).
  final class Field: NSTextView {
    var onFocus: (Bool) -> Void = { _ in }
    override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { onFocus(true) }; return ok }
    override func resignFirstResponder() -> Bool { let ok = super.resignFirstResponder(); if ok { onFocus(false) }; return ok }
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = Field(frame: .zero)
    view.minSize = .zero
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.textContainer?.widthTracksTextView = true
    scroll.documentView = view
    view.onFocus = { [weak coordinator = context.coordinator] on in
      DispatchQueue.main.async { coordinator?.parent.focused = on }
    }
    view.delegate = context.coordinator
    view.drawsBackground = false
    view.isRichText = false
    view.allowsUndo = true
    view.font = Self.font
    view.textColor = NSColor(Ink.text)
    view.insertionPointColor = NSColor(Ink.blue)
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.string = text
    context.coordinator.view = view
    DispatchQueue.main.async { context.coordinator.measure() } // the keyboard stays where it is: ↵ or a click brings it here
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let c = context.coordinator
    c.parent = self
    guard let view = c.view else { return }
    if view.string != text {
      view.string = text
      c.measure()
    }
    view.textColor = NSColor(Ink.text)
    if focusToken != c.focusToken {
      c.focusToken = focusToken
      DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerText
    weak var view: NSTextView?
    var focusToken: Int

    init(_ parent: ComposerText) {
      self.parent = parent
      focusToken = parent.focusToken
    }

    func textDidChange(_ n: Notification) {
      guard let view else { return }
      parent.text = view.string
      measure()
    }


    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        let mods = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option]) ?? []
        if !mods.isEmpty { textView.insertNewlineIgnoringFieldEditor(nil); return true }
        if textView.hasMarkedText() { return false } // an input method is composing
        parent.send()
        return true
      case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        textView.window?.makeFirstResponder(nil)
        parent.leave()
        return true
      default:
        return false
      }
    }

    // One line to 22, then it scrolls: a long prompt stays readable while it is written.
    func measure() {
      guard let view, let container = view.textContainer, let layout = view.layoutManager else { return }
      layout.ensureLayout(for: container)
      let line = layout.defaultLineHeight(for: ComposerText.font)
      let used = max(layout.usedRect(for: container).height, line)
      let h = min(used, line * ComposerText.maxLines).rounded(.up)
      if abs(h - parent.height) > 0.5 { DispatchQueue.main.async { self.parent.height = h } }
      view.enclosingScrollView?.hasVerticalScroller = used > line * ComposerText.maxLines
    }
  }
}

// MARK: inspector

// A ticket's side column: what the user can do to it, on one grid (labels and values at the same left edge, hovers
// spilling into the margin). The next step when the page does not already hold it; on an agent's tab, what its other
// agents hold; the ticket's PRs, its properties (each one a click on its own shared actions, the panel's words and
// keys), the context its agents get, and last what was decided lately.
struct Inspector: View {
  @Bindable var model: IDEModel
  var body: some View {
    ScrollView {
      if let t = model.topic {
        let agents = model.agents(of: t.id)
        let onPage = model.shownTab == nil ? Set(model.ticketWaiting(t.id).map(\.agent)) : []
        VStack(alignment: .leading, spacing: 22) {
          // What to do next, unless it is already in front of the user: the agent's tab, or its items on the page.
          let step = NextStep.of(t)
          if step.action != .goAgent(model.shownTab ?? -1), !onPage.contains(where: { step.action == .goAgent($0) }) {
            NextStepCard(step: model.withWhere(step)) { model.next($0) }
          }
          // On an agent's tab, what its other agents hold, in their docks' order: a click brings it to the front of
          // its agent's dock. On the ticket's page they are all in the page's stack, so not here twice.
          if let shown = model.shownTab {
            let open = agents.filter { $0.status != "ended" && $0.id != shown }.flatMap { a in model.waiting(a.id).map { (a, $0) } }
            if !open.isEmpty {
              SideSection(tr("À décider"), count: open.count) {
                ForEach(Array(open.enumerated()), id: \.element.1.id) { n, pair in
                  WaitRow(kind: pair.1.kind, headline: pair.1.headline, divider: n > 0, lines: 2) {
                    model.openProposal(agent: pair.0.id, id: pair.1.id, expand: false)
                  }
                  .help(tr("Proposé par %@", model.title(pair.0)))
                  .padding(.horizontal, -12)
                }
              }
            }
          }
          // Its PRs on every tab; none yet while an agent codes: why, in its branch's terms, where the user looks for it.
          if !t.prs.isEmpty || agents.contains(where: { $0.kind == "fix" }) || model.branches[t.id]?.name != nil {
            SideSection(tr("Pull requests")) {
              ForEach(t.prs, id: \.url) { pr in
                PRRow(pr: pr) { if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) } }.padding(.horizontal, -8)
                  .demoAnchor("side-pr-\(pr.number)")
              }
              if t.prs.isEmpty { NoPRRow(detail: model.branches[t.id]?.noPR).padding(.horizontal, -8) }
            }
          }
          // On an agent's tab, that agent's own; the ticket's page has them all already.
          if let tab = model.shownTab { ShotGalleryView(model: model, topic: t.id, size: .side, agent: tab) }
          Properties(model: model, topic: t, cwd: agents.first { $0.status != "ended" }?.cwd ?? agents.first?.cwd)
          NoteField(model: model, topic: t.id)
          // The agent on screen keeps its own decisions in its conversation: never twice on screen.
          let decided = agents.filter { $0.id != model.shownTab }.flatMap { a in
            (model.transcripts[a.id]?.items ?? []).compactMap { item -> (EngineAgent, String, String, [ProposedAction], Bool)? in
              if case .proposal(_, let id, let r, let acts, let applied?) = item { return (a, id, r, acts, applied) }
              return nil
            }
          }.suffix(3)
          if !decided.isEmpty {
            SideSection(tr("Décidé")) {
              ForEach(Array(decided), id: \.1) { d in
                DecisionTrace(kind: .card(ProposedAction.kind(d.3)), headline: ProposedAction.headline(d.3, title: model.topicTitle) ?? d.2,
                              verdict: d.4 ? tr("Appliqué") : tr("Ignoré"), yes: d.4, help: d.2 + " · " + model.title(d.0), lines: 2) { EmptyView() }
              }
            }
          }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .scrollIndicators(.never)
  }
}

// A section of the side column: its label, then its rows on the column's grid.
// link: an action on the whole section, on the header's right (« Tout voir › »).
struct SideSection<Content: View>: View {
  var title: String
  var count: Int? = nil
  var link: (title: String, action: () -> Void)? = nil
  @ViewBuilder var content: Content
  init(_ title: String, count: Int? = nil, link: (title: String, action: () -> Void)? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.count = count
    self.link = link
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
        if let count { Text(verbatim: "\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.faint) }
        if let link {
          Spacer(minLength: 8)
          HeaderLink(title: link.title, action: link.action)
        }
      }
      .padding(.bottom, 4)
      content
    }
  }
}

// The ticket's facts as name and value: its status here, its reminder, its Notion status, who raised it, its parent,
// its folder. A click on a value does its action, or lists its actions when it has several: the shared TicketActions,
// the panel's words and keys, so nothing here is the IDE's own.
struct Properties: View {
  @Bindable var model: IDEModel
  var topic: Topic
  var cwd: String?
  var body: some View {
    let t = topic
    let acts = model.topicActions
    let status = acts.filter { if case .status(let s) = $0.op { return s != "seen" }; return false }
    let remind = acts.filter { $0.op == .remind || $0.op == .unremind }
    SideSection(tr("Propriétés")) {
      PropertyRow(label: tr("Statut"), actions: status, perform: model.perform) {
        Text(Self.state(t)).foregroundStyle(Ink.text)
      }
      if t.reminder != nil || !remind.isEmpty {
        PropertyRow(label: tr("Rappel"), actions: remind, perform: model.perform) {
          if let r = t.reminder {
            Text(r.when().prefix(1).uppercased() + r.when().dropFirst() + (r.text.isEmpty ? "" : " · " + r.text))
              .foregroundStyle(r.firedAt == nil ? Ink.calendar : Ink.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
          } else {
            Text(tr("Aucun")).foregroundStyle(Ink.faint)
          }
        }
      }
      PropertyRow(label: "Notion", actions: acts.filter { $0.op == .notion }, perform: model.perform) {
        HStack(spacing: 5) {
          if !t.notionStatus.isEmpty { Circle().fill(Ink.status(t.notionStatus)).frame(width: 6, height: 6) }
          Text(t.notionStatus.isEmpty ? tr("Ouvrir") : t.notionStatus).foregroundStyle(Ink.text).lineLimit(1)
          Icon(.arrowUpRight, size: 12, line: 1.5).foregroundStyle(Ink.faint)
        }
      }
      if let by = t.by, !by.isEmpty {
        PropertyRow(label: tr("Par")) {
          Text(by.joined(separator: ", ")).foregroundStyle(Ink.text).lineLimit(1).help(tr("Sur le ticket : %@", (t.people ?? by).joined(separator: ", ")))
        }
      }
      if let parent = t.parent {
        PropertyRow(label: tr("Parent")) { Text(parent).foregroundStyle(Ink.text).lineLimit(1).help(parent) }
      }
      if let cwd {
        PropertyRow(label: tr("Dossier"), tap: { model.reveal(cwd) }) {
          Text((cwd as NSString).lastPathComponent).font(.mono(12)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            .help((cwd as NSString).abbreviatingWithTildeInPath)
        }
      }
    }
  }

  // The ticket's state in the inbox, in the words of its actions.
  static func state(_ t: Topic) -> String {
    switch t.state {
    case "doing": return tr("En cours")
    case "done": return tr("Terminé")
    case "ignored": return tr("Ignoré")
    case "new": return tr("Nouveau")
    default: return tr("À faire")
    }
  }
}

// One property: its name in a fixed column, its value. One action: a click does it. Several: a click lists them,
// each with its key, at the row.
struct PropertyRow<Value: View>: View {
  var label: String
  var actions: [TicketAction] = []
  var perform: (TicketAction) -> Void = { _ in }
  var tap: (() -> Void)? = nil
  @ViewBuilder var value: Value
  @State private var hover = false
  var body: some View {
    let live = tap != nil || !actions.isEmpty
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(label).foregroundStyle(Ink.faint).frame(width: 68, alignment: .leading)
      value
      Spacer(minLength: 6)
      if hover, actions.count > 1 {
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.faint)
      }
    }
    .font(.system(size: 12.5))
    .padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 28)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover && live ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture {
      if let tap { tap() }
      else if actions.count == 1 { perform(actions[0]) }
      else if actions.count > 1 { ActionMenu.pop(actions, perform) }
    }
    .help(actions.count == 1 ? actions[0].label + (actions[0].key.isEmpty ? "" : "  " + actions[0].key) : "")
    .padding(.horizontal, -8)
  }
}

// Shared actions as a native menu at the pointer, their keys shown as the menu bar shows them.
@MainActor
enum ActionMenu {
  final class Item: NSMenuItem {
    var run: () -> Void = {}
    @objc func fire() { run() }
  }
  static func pop(_ actions: [TicketAction], _ perform: @escaping (TicketAction) -> Void) {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for a in actions {
      let (key, mods) = equivalent(a.key)
      let item = Item(title: a.label, action: #selector(Item.fire), keyEquivalent: key)
      item.keyEquivalentModifierMask = mods
      item.target = item
      item.run = { perform(a) }
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }
  // "⇧⌘L" → ("l", [.shift, .command]); "⌘⌫" → backspace.
  static func equivalent(_ key: String) -> (String, NSEvent.ModifierFlags) {
    var mods: NSEvent.ModifierFlags = []
    var rest = ""
    for c in key {
      switch c {
      case "⌘": mods.insert(.command)
      case "⇧": mods.insert(.shift)
      case "⌥": mods.insert(.option)
      case "⌃": mods.insert(.control)
      default: rest.append(c)
      }
    }
    if rest == "⌫" { rest = "\u{8}" }
    return (rest.lowercased(), mods)
  }
}

struct SuggestionList: View {
  @Bindable var model: IDEModel
  var body: some View {
    let items = model.suggestions
    VStack(alignment: .leading, spacing: 1) {
      Text(model.presetsOpen ? tr("Combinaisons") : tr("Filtres")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
        .padding(.horizontal, 8).padding(.vertical, 4)
      ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
        Button { model.accept(s) } label: {
          HStack(spacing: 10) {
            Text(s.label).font(model.presetsOpen ? .system(size: 12.5, weight: .medium) : .mono(12, .medium)).foregroundStyle(Ink.bright)
            Spacer()
            Text(s.hint).font(model.presetsOpen ? .mono(11) : .system(size: 11.5)).foregroundStyle(model.presetsOpen ? Ink.blueLight : Ink.muted).lineLimit(1)
          }
          .padding(.horizontal, 8).frame(height: 28)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(i == model.suggestIndex ? Ink.highlight : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { model.suggestIndex = i } }
      }
      HStack(spacing: 6) {
        Kbd("⇥"); Text(tr("compléter")); Kbd("↑↓"); Text(tr("choisir")); Kbd("esc"); Text(tr("fermer"))
      }
      .font(.system(size: 11)).foregroundStyle(Ink.faint).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
    }
    .padding(6)
    .frame(width: 360)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.text.opacity(0.12)))
    .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
  }
}

// The line between two panes, dragged to resize the side one within its range; a double click puts it back.
struct Splitter: View {
  @Binding var width: Double
  var range: ClosedRange<Double>
  var standard: Double
  var grows: HorizontalEdge // the side the pane gets wider towards
  @State private var start: Double?
  @State private var hover = false

  var body: some View {
    Rectangle().fill(hover || start != nil ? Ink.selStroke : Ink.line).frame(width: 1)
      .padding(.horizontal, 3)
      .contentShape(Rectangle())
      .padding(.horizontal, -3)
      .onHover { inside in
        hover = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { g in
          let from = start ?? width
          start = from
          let d = grows == .trailing ? g.translation.width : -g.translation.width
          width = min(range.upperBound, max(range.lowerBound, from + d))
        }
        .onEnded { _ in start = nil })
      .onTapGesture(count: 2) { width = standard }
      .zIndex(1)
  }
}

// The panel's "next step": what the ticket asks for now, and the button that does it (↵ in the panel).
struct NextStepCard: View {
  var step: NextStep
  var perform: (NextStep.Action) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 8) {
        Circle().fill(Self.color(step.tone)).frame(width: 7, height: 7).padding(.top, 5)
        VStack(alignment: .leading, spacing: 3) {
          Text(step.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.bright)
            .fixedSize(horizontal: false, vertical: true)
          Text(step.subtitle).font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
      }
      ActionButton(title: step.button, primary: true) { perform(step.action) }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.line))
  }

  static func color(_ tone: NextStep.Tone) -> Color {
    switch tone {
    case .amber: return Ink.amberDot
    case .red: return Ink.red
    case .green: return Ink.green
    case .blue: return Ink.blue
    case .cyan: return Ink.cyan
    case .neutral: return Ink.faint
    }
  }
}

// A browser tab's outline, open at the bottom: flares out of the strip's line, rises with rounded top corners, and
// flares back. The stroke has no bottom edge, so the tab reads as one surface with the content under it.
struct TabShape: Shape {
  var radius: CGFloat
  var flare: CGFloat
  // How far above the bottom edge the flares land: half a point for the outline, so its flares meet the strip's 1 pt
  // line on its middle instead of hanging under it.
  var lift: CGFloat = 0
  func path(in r: CGRect) -> Path {
    var p = Path()
    let top = r.minY + 0.5, bottom = r.maxY - lift, left = r.minX + flare, right = r.maxX - flare
    p.move(to: CGPoint(x: r.minX, y: bottom))
    p.addQuadCurve(to: CGPoint(x: left, y: bottom - flare), control: CGPoint(x: left, y: bottom))
    p.addLine(to: CGPoint(x: left, y: top + radius))
    p.addQuadCurve(to: CGPoint(x: left + radius, y: top), control: CGPoint(x: left, y: top))
    p.addLine(to: CGPoint(x: right - radius, y: top))
    p.addQuadCurve(to: CGPoint(x: right, y: top + radius), control: CGPoint(x: right, y: top))
    p.addLine(to: CGPoint(x: right, y: bottom - flare))
    p.addQuadCurve(to: CGPoint(x: r.maxX, y: bottom), control: CGPoint(x: right, y: bottom))
    return p
  }
}

// Claude Code's spinner line, for a working agent: what it does, for how long, the tokens it wrote this turn, and one
// line per running sub-agent with the tool it is on.
struct ActivityLine: View {
  var activity: AgentActivity
  static let frames = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"]

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.12)) { context in
      let start = Clock.parse(activity.since) ?? context.date
      let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.12)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 7) {
          Text(Self.frames[tick % Self.frames.count]).font(.mono(13, .semibold)).foregroundStyle(Ink.cyan).frame(width: 14)
          Text(Self.label(activity)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text)
          Text(tr("(%@ · ↓ %@ tokens)", Self.elapsed(context.date.timeIntervalSince(start)), Self.tokens(activity.tokens)))
            .font(.mono(11.5)).foregroundStyle(Ink.faint)
        }
        ForEach(activity.subagents, id: \.id) { s in
          HStack(spacing: 6) {
            Text("└").font(.mono(12)).foregroundStyle(Ink.faint).frame(width: 14)
            Text(s.type).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
            Text(s.description).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
            if let tool = s.tool { Text(verbatim: "· \(tool)").font(.mono(11.5)).foregroundStyle(Ink.faint) }
          }
        }
      }
    }
    .frame(maxWidth: IDEModel.measure, alignment: .leading)
    .padding(.horizontal, 24).padding(.vertical, 6)
    .frame(maxWidth: .infinity)
  }

  static func label(_ a: AgentActivity) -> String {
    switch a.state {
    case "writing": return tr("Écrit…")
    case "tool":
      switch a.tool ?? "" {
      case "Task", "Agent": return a.subagents.count > 1 ? tr("Lance %d sous-agents…", a.subagents.count) : tr("Lance un sous-agent…")
      case "Bash": return tr("Exécute une commande…")
      case "Edit", "MultiEdit", "Write", "NotebookEdit": return tr("Modifie le code…")
      case "Read", "Grep", "Glob": return tr("Lit le code…")
      case "WebFetch", "WebSearch": return tr("Cherche sur le web…")
      default: return a.tool.map { tr("Utilise %@…", $0) } ?? tr("Utilise un outil…")
      }
    default: return tr("Réfléchit…")
    }
  }

  static func elapsed(_ s: TimeInterval) -> String {
    let t = max(0, Int(s))
    return t < 60 ? "\(t)s" : "\(t / 60)m \(t % 60)s"
  }

  static func tokens(_ n: Int) -> String {
    n < 1000 ? "\(n)" : (Double(n) / 1000).formatted(.number.precision(.fractionLength(1)).locale(L10n.locale)) + "k"
  }
}

// The Claude plan's usage over a window (Claude Code's /usage): % used, a thin gauge, the reset in the tooltip.
// Neutral below 75 %, amber up to 90 %, red past it.
struct UsageGauge: View {
  var label: String
  var window: Usage.Window
  var body: some View {
    let color = window.percent >= 90 ? Ink.red : window.percent >= 75 ? Ink.amberDot : Ink.muted
    HStack(spacing: 6) {
      Text(label).foregroundStyle(Ink.faint)
      ZStack(alignment: .leading) {
        Capsule().fill(Ink.fillStrong)
        Capsule().fill(color).frame(width: 34 * CGFloat(min(100, window.percent)) / 100)
      }
      .frame(width: 34, height: 4)
      Text(tr("%d %%", window.percent)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(color == Ink.muted ? Ink.text : color)
    }
    .help(window.resetsAt.flatMap { Clock.parse($0) }.map { tr("Usage du forfait Claude · remis à zéro %@", $0.formatted(.dateTime.weekday(.wide).day().month().hour().minute().locale(L10n.locale))) } ?? tr("Usage du forfait Claude"))
    .padding(.trailing, 6)
  }
}

// The ticket tab's second line: Notion status, the Notion link, its PRs, its worktree. Small links, not sections.
// On the ticket's own page (bare), the number and the links stay out: the breadcrumb has the number and Notion, the
// side column the folder.
struct TicketMeta: View {
  @Bindable var model: IDEModel
  var topic: Topic
  var cwd: String?
  var bare = false
  var body: some View {
    HStack(spacing: 14) {
      if !bare { Text(verbatim: "#\(topic.id)").font(.mono(11.5)).foregroundStyle(Ink.faint) }
      if !topic.notionStatus.isEmpty {
        HStack(spacing: 5) {
          Circle().fill(Ink.status(topic.notionStatus)).frame(width: 6, height: 6)
          Text(topic.notionStatus).foregroundStyle(Ink.text)
        }
        .fixedSize()
      }
      if let tag = topic.tag { Text(tag).foregroundStyle(Ink.muted) }
      if let parent = topic.parent {
        Text(verbatim: "↳ \(parent)").foregroundStyle(Ink.muted).help(tr("Ticket parent : %@", parent))
      }
      if let by = topic.by, !by.isEmpty {
        Text(tr("par %@", by.joined(separator: ", "))).foregroundStyle(Ink.muted)
          .help(tr("Sur le ticket : %@", (topic.people ?? by).joined(separator: ", ")))
      }
      if !bare { link("Notion") { model.openNotion() } }
      if !bare, let cwd { link((cwd as NSString).lastPathComponent, symbol: "folder") { model.reveal(cwd) }.help((cwd as NSString).abbreviatingWithTildeInPath) }
    }
    .font(.system(size: 12))
    .lineLimit(1)
  }

  private func link(_ title: String, symbol: String? = nil, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let symbol { Image(systemName: symbol).font(.system(size: 10.5)) }
        Text(title)
        if symbol == nil { Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
      }
      .foregroundStyle(Ink.blueLight)
    }
    .buttonStyle(.plain)
  }
}

// A quiet button: its label and shortcut on a hairline, filled on hover.
struct GhostButton: View {
  var title: String
  var key: String
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text)
        Text(key).font(.system(size: 11)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 10).frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Ink.fill : .clear))
      .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Ink.line))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}

// A run of tool calls as one line: how many, which tools, and how it went; it opens on the calls. Open while one of
// them still runs, so the work in progress stays in sight.
struct ToolGroup: View {
  var tools: [TranscriptItem]
  var root: String?
  var reveal = false // « Voir dans l'échange » or the last message landed in it: opened
  @State private var open = false
  @State private var hover = false

  var body: some View {
    let names = tools.compactMap { if case .tool(_, _, let n, _, _, _) = $0 { return Transcript.toolName(n) }; return nil }
    let states = tools.compactMap { if case .tool(_, _, _, _, let s, _) = $0 { return s }; return nil }
    let failed = states.filter { $0 == .failed }.count
    // "Bash ×3 · Read · Edit ×2", in order of first use.
    let counts = names.reduce(into: [(String, Int)]()) { acc, n in
      if let i = acc.firstIndex(where: { $0.0 == n }) { acc[i].1 += 1 } else { acc.append((n, 1)) }
    }
    let list = counts.map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }.joined(separator: " · ")
    // Commands only: "9 commandes", then the one running, else the last one, as the terminal's prompt shows it.
    let commands = tools.filter(\.isCommand)
    let shown = tools.last { if case .tool(_, _, _, _, .running, _) = $0 { return true }; return false } ?? commands.last
    let shell: String? = shown.flatMap { if case .tool(_, _, "Bash", let s, _, _) = $0 { return "$ " + s.replacingOccurrences(of: "\n", with: " ") }; return nil }
    let title = commands.count == tools.count ? tr(tools.count == 1 ? "%d commande" : "%d commandes", tools.count) : tr("%d outils", tools.count)
    VStack(alignment: .leading, spacing: 2) {
      Button { open.toggle() } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.faint)
            .rotationEffect(.degrees(open ? 90 : 0))
          Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.bright)
          Text(open || shell == nil ? list : shell!).font(.mono(12)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 8)
          if states.contains(.running) { ProgressView().controlSize(.mini) }
          if failed > 0 {
            Text(tr("%d en échec", failed)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Ink.red)
          }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fill : .clear))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hover = $0 }
      if open {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(tools) { t in
            if case .tool(_, _, let name, let summary, let state, let output) = t {
              ToolRow(name: name, summary: summary, state: state, output: output, root: root).padding(.horizontal, 10)
            }
          }
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Rectangle().fill(Ink.line).frame(width: 1).padding(.leading, 14).padding(.vertical, 4) }
      }
    }
    .padding(.horizontal, -10)
    .animation(.easeOut(duration: 0.15), value: open)
    .onChange(of: reveal, initial: true) { if reveal { open = true } }
  }
}

// A shell command as the terminal shows it: the whole command, highlighted, then the first lines of its output and
// how many more there are (a click shows them all).
struct BashRow: View {
  var command: String
  var state: ToolState
  var output: String
  @State private var full = false
  static let head = 6

  var body: some View {
    let lines = output.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("$").font(.mono(12, .semibold)).foregroundStyle(state == .failed ? Ink.red : Ink.cyan)
        Text(Colorize.code(command, language: "bash")).font(.mono(12)).lineSpacing(2).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        switch state {
        case .running: ProgressView().controlSize(.mini)
        case .failed: Text(tr("échec")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.red)
        case .ok: EmptyView()
        }
      }
      if !output.isEmpty {
        let shown = full ? lines[...] : lines.prefix(Self.head)
        HStack(alignment: .top, spacing: 8) {
          Text("└").font(.mono(12)).foregroundStyle(Ink.faint)
          VStack(alignment: .leading, spacing: 2) {
            let text = shown.joined(separator: "\n")
            Text(Ansi.has(text) ? Ansi.render(text) : Colorize.code(text, language: Highlight.language(nil, output)))
              .font(.mono(11.5)).lineSpacing(2).foregroundStyle(Ink.muted).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if lines.count > Self.head {
              Button { full.toggle() } label: {
                Text(full ? tr("Réduire") : tr("… +%d lignes", lines.count - Self.head)).font(.mono(11.5)).foregroundStyle(Ink.faint)
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.fill))
  }
}

// MARK: pilots

// A parent with its children: the pilot's mark everywhere (sidebar, tab, banner).
struct PilotIcon: View {
  var size: CGFloat = 13
  var body: some View {
    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: size, weight: .medium)).foregroundStyle(Ink.blueLight)
      .accessibilityHidden(true)
  }
}

// The middle for a pilot: its one tab, its conversation (children's reports in it), what it waits for, its composer.
struct PilotPane: View {
  @Bindable var model: IDEModel
  var pilotId: Int
  var header = true // Inbox IDE 2 names it in its breadcrumb instead
  var body: some View {
    VStack(spacing: 0) {
      if header { HStack(alignment: .bottom, spacing: 0) {
        HStack(spacing: 7) {
          let drafter = model.agent(pilotId)?.kind == "tickets"
          if drafter { Image(systemName: "square.and.pencil").font(.system(size: 11.5)).foregroundStyle(Ink.blue) } else { PilotIcon(size: 11.5) }
          Text(verbatim: drafter ? (model.agent(pilotId).map { model.title($0) } ?? "") : tr("Pilote · %@", model.agent(pilotId).map { model.title($0) } ?? "")).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(1)
        }
        .padding(.horizontal, 12).frame(height: 28)
        .background(alignment: .top) {
          ZStack { TabShape(radius: 9, flare: 7).fill(Ink.bg); TabShape(radius: 9, flare: 7, lift: 0.5).stroke(Ink.tabLine, lineWidth: 1) }
            .frame(height: 28).padding(.horizontal, -7)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 15)
      .frame(height: 34, alignment: .bottom)
      .background(alignment: .bottom) { ZStack(alignment: .bottom) { Ink.strip; Rectangle().fill(Ink.tabLine).frame(height: 1) } } }
      TranscriptView(model: model, agentId: pilotId).id(pilotId)
      DecisionDock(model: model, agentId: pilotId)
      if let activity = model.activities[pilotId] { ActivityLine(activity: activity) }
      Composer(model: model, agentId: pilotId)
    }
  }
}

// Something the user decided, where it was asked in the conversation: one quiet line, like an event in a timeline. The
// kind's mark, what it did, the verdict on the right; a request opens on what it asked. While it waits it is not
// here but in the dock, right below: never twice on screen.
struct DecisionTrace<Detail: View>: View {
  var kind: Waiting.Kind
  var headline: String
  var verdict: String
  var yes: Bool
  var help: String = ""
  var opens = false // a request whose title does not say it all opens on it
  var lines = 1 // the side column is narrow: there the headline wraps on two lines rather than lose its end
  @ViewBuilder var detail: Detail
  @State private var open = false
  @State private var hover = false
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        WaitLook.mark(kind, size: 16, dim: !yes)
        Text(headline).font(.system(size: 12.5)).foregroundStyle(yes ? Ink.muted : Ink.faint).lineLimit(lines)
          .fixedSize(horizontal: false, vertical: lines > 1)
        Spacer(minLength: 12)
        HStack(spacing: 4) {
          Image(systemName: yes ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold))
          Text(verdict).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(yes ? Ink.green : Ink.faint).fixedSize()
        if opens {
          Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.faint)
            .rotationEffect(.degrees(open ? 90 : 0))
        }
      }
      .padding(.horizontal, 8).padding(.vertical, lines > 1 ? 4 : 0).frame(minHeight: 26)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover && opens ? Ink.fill : .clear))
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture { if opens { open.toggle() } }
      .help(help)
      if open {
        detail
          .padding(.horizontal, 11).padding(.vertical, 9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.side))
          .padding(.leading, 32)
      }
    }
    .padding(.horizontal, -8) // the line's text lines up with the prose, its hover spills into the margin
  }
}

// What waits on the user in an agent, pinned above its composer: its requests (they hold the agent), then its cards in
// the order they came. One item is in front, open, with the only keys on screen; the others are one line each, a
// click or ⌘↑ / ⌘↓ brings one forward. Answering one brings the next forward, so ⌘↵ walks the stack.
struct DecisionDock: View {
  @Bindable var model: IDEModel
  var agentId: Int
  var body: some View {
    let list = model.waiting(agentId)
    if !list.isEmpty {
      ScrollView {
        DecisionStack(model: model, list: list.map { (agentId, $0) }, front: model.front(agentId).map { (agentId, $0) }) { _, w in
          withAnimation(.easeOut(duration: 0.15)) { model.openProposal(agent: agentId, id: w.id, expand: false) }
        }
        .frame(maxWidth: IDEModel.measure)
        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
      }
      .frame(maxHeight: 460)
      .fixedSize(horizontal: false, vertical: true)
      .background(Ink.bg)
      .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
    }
  }
}

// The dock's stack, wherever things wait on the user: its head (how many, which one is in front, nothing changes before
// their choice), the item in front open, the others one line each between hairlines. The dock holds one agent's items;
// a ticket's page holds all of its agents'.
struct DecisionStack: View {
  @Bindable var model: IDEModel
  var list: [(agent: Int, item: Waiting)]
  var front: (agent: Int, item: Waiting)?
  var bring: (Int, Waiting) -> Void
  var body: some View {
    let isFront = { (p: (agent: Int, item: Waiting)) in p.agent == front?.agent && p.item.id == front?.item.id }
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(tr("À décider")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
        Text(verbatim: "\(list.count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.faint)
        Spacer()
        if list.count > 1, let i = list.firstIndex(where: isFront) {
          Text(tr("%d sur %d", i + 1, list.count)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Ink.muted)
          Kbd("⌘↑↓").help(tr("L’élément précédent ou suivant devant (le composer vide)"))
          Text("·").foregroundStyle(Ink.faint)
        }
        Text(tr("Rien ne change avant ton choix")).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 2).padding(.bottom, 8)
      ForEach(Array(list.enumerated()), id: \.element.item.id) { n, p in
        if isFront(p) {
          FrontItem(model: model, agentId: p.agent, item: p.item).padding(.vertical, 4)
        } else {
          WaitRow(kind: p.item.kind, headline: p.item.headline, divider: n > 0 && !isFront(list[n - 1])) { bring(p.agent, p.item) }
            .help(model.agent(p.agent).map { tr("Proposé par %@", model.title($0)) } ?? "")
        }
      }
    }
  }
}

// The item in front, by its kind: the same card, head, title and buttons for all three.
struct FrontItem: View {
  @Bindable var model: IDEModel
  var agentId: Int
  var item: Waiting
  var body: some View {
    switch item.body {
    case .permission(let r, let tool, let input):
      PermissionCard(tool: tool, input: input, why: model.transcripts[agentId]?.reasons[r], learn: model.transcripts[agentId]?.learns[r],
                     allow: { model.accept(agentId, item) }, refuse: { model.decline(agentId, item) },
                     always: { model.answer(agentId, r, allow: true, remember: true) },
                     by: model.shownTab == agentId ? nil : AgentLink(model, agentId, verb: tr("Demandé par")))
    case .question(let r, let questions, _):
      QuestionCard(model: model, request: r, questions: questions, send: { model.accept(agentId, item) }, skip: { model.decline(agentId, item) })
    case .card(let reason, let actions):
      FrontCard(model: model, agentId: agentId, id: item.id, reason: reason, actions: actions)
    }
  }
}

// A card in front: its kind, what applying it does, when or for whom, why, and its verb (Clore le ticket…) / Ignorer with their keys.
// Lire tout opens it in place (Esc folds it back), with who proposed it.
struct FrontCard: View {
  @Bindable var model: IDEModel
  var agentId: Int
  var id: String
  var reason: String
  var actions: [ProposedAction]
  var body: some View {
    let kind = ProposedAction.kind(actions)
    let full = model.expandedCard == id
    let brief = actions.count == 1 && ["build", "verify"].contains(actions[0].op) ? (actions[0].text ?? "") : ""
    // A Suite is its title, cut at two lines until read in full.
    let next = actions.count == 1 && actions[0].op == "next" ? (actions[0].text ?? "") : ""
    let long = brief.split(separator: "\n").count > 2 || brief.count > 220 || reason.count > 160 || next.count > 140
    // Crew's own "Retenir ?" asks a question its title already answers.
    let why = reason.hasSuffix("?") && kind == .crew ? "" : reason
    // Who proposed it, a link to its sub-tab: always on a ticket's page, on its own agent's tab once read in full;
    // never on the conversation or pilot page that proposed it, where it would name the page itself.
    let by = (full || model.shownTab != agentId) && model.page != .pilot(agentId) ? AgentLink(model, agentId) : nil
    Card(accent: CardKind.accent(kind), spacing: 0) {
      CardHead(label: kind.label, color: CardKind.text(kind), by: by) { CardKind.mark(kind, size: 18) }
      CardTitle(text: ProposedAction.headline(actions, title: model.topicTitle) ?? reason, full: full)
        .padding(.top, 9)
      if actions.count > 1 {
        VStack(alignment: .leading, spacing: 0) { ForEach(actions) { a in ProposalRow(model: model, action: a) } }
          .padding(.top, 6).padding(.horizontal, -8)
      } else if let a = actions.first {
        Text(Self.detail(a, model: model)).font(.system(size: 12)).foregroundStyle(Ink.faint).lineLimit(1).padding(.top, 3)
      }
      if !why.isEmpty {
        Text(why).font(.system(size: 12.5)).foregroundStyle(Ink.muted).lineSpacing(2)
          .lineLimit(full ? nil : 2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          .padding(.top, 8)
      }
      if !brief.isEmpty {
        Text(brief).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineSpacing(3)
          .lineLimit(full ? nil : 2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          .padding(.horizontal, 11).padding(.vertical, 9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.side))
          .padding(.top, 10)
      }
      HStack(spacing: 8) {
        // An autonomy card is a permission: the permission's yes (this agent, ⌘↵) and its "toujours" (every agent).
        let op = actions.count == 1 ? actions[0].op : ""
        ActionButton(title: ProposedAction.verb(actions), key: "⌘↵", primary: true, tint: CardKind.accent(kind)) {
          model.applyProposal(agentId, id, actions)
        }
        .demoAnchor("apply")
        .demoAnchor("apply-\(op)")
        .help(op == "autonomy" ? tr("Pour cet agent seulement, tant qu’il tourne") : "")
        if op == "autonomy" {
          ActionButton(title: tr("Toujours autoriser"), primary: false) { model.applyProposal(agentId, id, actions, always: true) }
            .help(tr("Retenu pour tous tes agents sur %@. Tu le retires dans Réglages (⌘,).", actions[0].host))
        }
        ActionButton(title: tr("Ignorer"), key: "⇧⌘⌫", primary: false) { model.ignoreProposal(agentId, id) }
          .demoAnchor("ignore-\(op)")
        if long {
          ActionButton(title: full ? tr("Réduire") : ReadMore.label, key: full ? "Esc" : nil, primary: false) {
            withAnimation(.easeOut(duration: 0.15)) { model.expandedCard = full ? nil : id }
          }
        }
        Spacer()
      }
      .padding(.top, 12)
    }
  }

  // The line under the title: when, what it touches, and who it is for.
  static func detail(_ a: ProposedAction, model: IDEModel) -> String {
    let t = model.topicTitle(a.topicId) ?? a.title
    let ticket = "#\(a.topicId)" + (t.isEmpty ? "" : " " + t)
    switch a.op {
    case "remind":
      let w = a.when == "prod" ? tr("Quand c’est en prod") : Reminder(kind: "date", dueAt: a.when).when()
      return w.prefix(1).uppercased() + w.dropFirst() + " · " + ticket
    case "remember": return tr("%@ · tu l’oublies dans Réglages (⌘,)", ProposedAction.scopeLabel(a.when))
    case "build": return tr("Un agent dédié change l’outillage (Crew compris) sur sa propre branche · ce ticket n’en dépend pas")
    case "verify": return tr("Ton agent le joue dans son navigateur de test · %@", ticket)
    case "next": return tr("Ton agent reprend avec cette suite · %@", ticket)
    case "notion_status": // where it is now in Notion, from the inbox's last read
      let now = model.topics.first { $0.id == a.topicId }?.notionStatus ?? ""
      return now.isEmpty ? tr("Statut Notion · %@", ticket) : tr("Statut Notion, aujourd’hui « %@ » · %@", now, ticket)
    case "login": return tr("Tu te connectes toi-même, dans une fenêtre Chrome à part · ton agent ne voit jamais ton mot de passe")
    case "logged": return tr("Fenêtre ouverte sur %@ · la fermer revient au même", a.host)
    case "autonomy": // what it wants to do there, after the host
      let what = (a.text ?? "").replacingOccurrences(of: #"^\S+\s*[:,;-]?\s*"#, with: "", options: .regularExpression)
      return tr("%@ · %@ seulement", what.isEmpty ? tr("Cliquer, saisir, choisir") : what.prefix(1).uppercased() + what.dropFirst(), a.host)
    default: return ticket
    }
  }
}

// One label for "read the rest" wherever a text is cut.
enum ReadMore { static var label: String { tr("Lire tout") } }

// An item behind the one in front: its mark, what it would do, its kind on the right. A plain row between hairlines;
// a click brings it forward.
struct WaitRow: View {
  var kind: Waiting.Kind
  var headline: String
  var divider = true
  var lines = 1 // two in the narrow side column, so the headline keeps its end
  var focus: () -> Void
  @State private var hover = false
  var body: some View {
    HStack(spacing: 9) {
      WaitLook.mark(kind, size: 16)
      Text(headline).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineLimit(lines)
        .fixedSize(horizontal: false, vertical: lines > 1)
      Spacer(minLength: 12)
      Text(WaitLook.label(kind)).font(.system(size: 11.5)).foregroundStyle(WaitLook.color(kind)).fixedSize()
    }
    .padding(.horizontal, 12).padding(.vertical, lines > 1 ? 7 : 0).frame(minHeight: 34)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fill : .clear))
    .overlay(alignment: .top) { if divider { Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 12) } }
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: focus)
  }
}

// What waits, by kind: its mark, its name and its colour. The user's code: a permission blue, a reminder calendar red,
// Crew's own cards violet with its face, a question and a ticket move neutral.
enum WaitLook {
  static func label(_ k: Waiting.Kind) -> String {
    switch k { case .permission: return tr("Autorisation"); case .question: return tr("Question"); case .card(let c): return c.label }
  }
  static func color(_ k: Waiting.Kind) -> Color {
    switch k { case .permission: return Ink.blueLight; case .question: return Ink.muted; case .card(let c): return CardKind.text(c) }
  }
  @ViewBuilder static func mark(_ k: Waiting.Kind, size: CGFloat, dim: Bool = false) -> some View {
    switch k {
    case .permission: CardKind.glyph(.squareTerminal, Ink.blue, size: size, dim: dim)
    case .question: CardKind.glyph(.messageSquareDot, Ink.faint, size: size, dim: dim)
    case .card(let c): CardKind.mark(c, size: size, dim: dim)
    }
  }
}

// A card's kind said by its colour and its mark: Crew's face (violet), a calendar (red), a ticket (neutral).
enum CardKind {
  static func accent(_ k: ProposedAction.Kind) -> Color {
    switch k { case .crew: return Ink.violetSolid; case .reminder: return Ink.calendarSolid; case .ticket, .permission: return Ink.blue }
  }
  static func text(_ k: ProposedAction.Kind) -> Color {
    switch k { case .crew: return Ink.violet; case .reminder: return Ink.calendar; case .ticket: return Ink.muted; case .permission: return Ink.blueLight }
  }
  @ViewBuilder static func mark(_ k: ProposedAction.Kind, size: CGFloat, dim: Bool = false) -> some View {
    switch k {
    case .crew: CrewAvatar(size: size, dim: dim)
    case .reminder: glyph(.clock, Ink.calendarSolid, size: size, dim: dim)
    case .ticket: glyph(.fileText, Ink.faint, size: size, dim: dim)
    case .permission: glyph(.globe, Ink.blue, size: size, dim: dim) // a permission's blue, a site's globe
    }
  }
  static func glyph(_ g: Lucide, _ fill: Color, size: CGFloat, dim: Bool = false) -> some View {
    Icon(g, size: size * 0.62, line: 1.7).foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(fill))
      .opacity(dim ? 0.55 : 1)
  }
}

// An item of the side column: its mark, what it would do, the agent holding it. A click brings it to the front of
// that agent's dock.
struct SideWaitRow: View {
  @Bindable var model: IDEModel
  var agent: EngineAgent
  var item: Waiting
  var body: some View {
    Button { model.openProposal(agent: agent.id, id: item.id, expand: false) } label: {
      HStack(alignment: .top, spacing: 9) {
        WaitLook.mark(item.kind, size: 16).padding(.top, 1)
        VStack(alignment: .leading, spacing: 1) {
          Text(item.headline).font(.system(size: 13)).foregroundStyle(Ink.text).lineLimit(2)
          Text(model.title(agent)).font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
    }
    .buttonStyle(HoverRow())
  }
}

// Crew's face, where Crew speaks itself (its own cards), never on an agent's words. From the app's bundle, or from
// the sources in a dev build.
enum CrewFace {
  static let image: NSImage? = Bundle.main.url(forResource: "CrewAvatar", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    ?? NSImage(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/CrewAvatar.png").standardized)
}

struct CrewAvatar: View {
  var size: CGFloat = 20
  var dim = false
  var body: some View {
    Group {
      if let img = CrewFace.image { Image(nsImage: img).resizable().interpolation(.high) } else { Circle().fill(Ink.violetSolid) }
    }
    .frame(width: size, height: size) // the app icon's own rounded square
    .opacity(dim ? 0.55 : 1)
  }
}

// A ticket in a card of several and what would happen to it; a click opens it.
struct ProposalRow: View {
  @Bindable var model: IDEModel
  var action: ProposedAction
  @State private var hover = false
  var body: some View {
    let a = action
    HStack(spacing: 8) {
      // A pilot is no ticket: its name and the user's instruction. A ticket outside the inbox: its Notion title.
      if a.op == "pilot" {
        Text(tr("« %@ »", a.title)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text).lineLimit(1)
        Text(a.text ?? "").font(.system(size: 12.5)).foregroundStyle(Ink.muted).lineLimit(1)
      } else {
        Text(verbatim: a.topicId > 0 ? "#\(a.topicId)" : "Notion").font(.mono(11)).foregroundStyle(Ink.faint)
        Text(model.topicTitle(a.topicId) ?? a.title).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineLimit(1)
      }
      Spacer(minLength: 12)
      Text(a.label()).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.text).lineLimit(1)
    }
    .padding(.horizontal, 8).frame(minHeight: 28)
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { if a.topicId > 0, !a.improvesCrew, a.op != "pilot" { model.open(page: .ticket(a.topicId)) } }
    .help(tr("Ouvrir #%d", a.topicId))
  }
}

// A child's report to its pilot, or the pilot's brief to a child: someone else's words, set apart from the user's.
// The three lines that close an agent's turn: labels in grey small caps in one column, each value on its line.
struct TurnSummaryBlock: View {
  let model: IDEModel
  var summary: TurnSummary
  var body: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
      row(tr("Fait"), summary.done)
      row(tr("En cours"), summary.running)
      row(tr("Suite"), summary.next)
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.fill.opacity(0.6)))
    .demoAnchor("summary")
  }
  func row(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(Ink.faint)
        .gridColumnAlignment(.leading)
      Text(InboxLinksView.attributed(value, model: model, size: 13)).textSelection(.enabled)
        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct ReportCard: View {
  var title: String
  var text: String
  @State private var full = false
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        if title == "Crew" { CrewAvatar(size: 14) } else { PilotIcon(size: 11) }
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.muted)
      }
      if !text.isEmpty {
        MarkdownView(full || text.count <= 600 ? text : String(text.prefix(600)) + "…", size: 13)
        if text.count > 600 {
          Button(full ? tr("Réduire") : ReadMore.label) { full.toggle() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Ink.blueLight)
        }
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.line))
  }
}

// The right column for a pilot: the queue (click a ticket to open it and its agent), the pace, pause and stop.
struct PilotInspector: View {
  @Bindable var model: IDEModel
  var pilotId: Int
  var controls = true // Inbox IDE 2 has Pause and Stop in its header
  var body: some View {
    let q = model.queues[pilotId]
    let info = model.agent(pilotId)?.pilot
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(tr("File")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
            Spacer()
            if let info { Text(tr("%d sur %d", info.done, info.total)).font(.system(size: 11.5)).foregroundStyle(Ink.faint) }
          }
          GeometryReader { g in
            ZStack(alignment: .leading) {
              Capsule().fill(Ink.fillStrong)
              Capsule().fill(Ink.green).frame(width: g.size.width * CGFloat(info?.done ?? 0) / CGFloat(max(1, info?.total ?? 1)))
            }
          }
          .frame(height: 5)
        }
        // By wave: a wave's tickets touch separate code and run side by side; a later wave waits for the one before.
        VStack(alignment: .leading, spacing: 12) {
          ForEach(q?.waves ?? [], id: \.wave) { wave in
            VStack(alignment: .leading, spacing: 1) {
              if (q?.waves.count ?? 0) > 1 || wave.wave != nil {
                Text(wave.wave.map { wave.items.count > 1 ? tr("Vague %d · en parallèle", $0) : tr("Vague %d", $0) } ?? (wave.items.allSatisfy { $0.state == "handled" || $0.state == "skipped" } ? tr("Hors plan") : tr("Pas encore planifiés")))
                  .font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint).padding(.horizontal, 8).padding(.bottom, 2)
              }
              ForEach(wave.items) { item in
                Button { model.openQueued(item) } label: { QueueRow(item: item) }.buttonStyle(HoverRow())
              }
            }
          }
        }
        .padding(.horizontal, -8)
        if let info {
          VStack(alignment: .leading, spacing: 8) {
            Text(tr("Agents à la fois, au plus")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
            Picker("", selection: Binding(get: { info.parallel }, set: { model.setPilot(pilotId, parallel: $0) })) {
              Text("1").tag(1); Text("2").tag(2); Text("3").tag(3); Text("4").tag(4)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(tr("Le pilote ne lance ensemble que des tickets qui touchent du code séparé. Une modification d’un fichier déjà changé par un autre agent t’attend sur son ticket, comme ses permissions."))
              .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            if controls {
              HStack(spacing: 8) {
                GhostButton(title: info.paused ? tr("Reprendre") : tr("Pause"), key: "") { model.setPilot(pilotId, paused: !info.paused) }
                GhostButton(title: tr("Arrêter le pilote"), key: "") { model.stop(pilotId) }
              }
            }
          }
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(.never)
    .task(id: pilotId) { await model.refreshQueue(pilotId) }
  }
}

struct QueueRow: View {
  var item: PilotItem
  var body: some View {
    let (mark, color, label): (String, Color, String) = switch item.phase {
    case .handled: ("✓", Ink.green, item.note ?? tr("traité"))
    case .skipped: ("–", Ink.faint, item.note ?? tr("passé"))
    case .working: ("●", Ink.cyan, AgentState.working.label)
    case .waiting: ("?", Ink.amber, item.childStatus == "failed" ? AgentState.failed.label : AgentState.needsOk.label)
    case .reported: ("●", Ink.blueLight, tr("a fini, le pilote lit"))
    case .todo: ("○", Ink.faint, "")
    }
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(mark).font(.system(size: 12, weight: .bold)).foregroundStyle(color).frame(width: 14)
      Text(verbatim: "#\(item.topicId)").font(.mono(11)).foregroundStyle(Ink.faint).frame(width: 38, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(item.title ?? "").font(.system(size: 12.5)).foregroundStyle(item.phase == .handled || item.phase == .skipped ? Ink.muted : Ink.text).lineLimit(1)
          Spacer(minLength: 4)
          Text(label).font(.system(size: 11.5)).foregroundStyle(color == Ink.faint ? Ink.faint : color).lineLimit(1)
        }
        if item.zone != nil || item.afterTopic != nil {
          HStack(spacing: 6) {
            if let zone = item.zone { Text(zone).font(.mono(10.5)).foregroundStyle(Ink.faint).lineLimit(1) }
            if let after = item.afterTopic { Text(tr("après #%d", after)).font(.system(size: 11)).foregroundStyle(Ink.faint) }
          }
        }
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5).frame(minHeight: 28).contentShape(Rectangle())
    .demoAnchor("queue-\(item.topicId)")
    .help(([item.title, item.note] + item.area.map(Optional.some)).compactMap { $0 }.joined(separator: " · "))
  }
}

// "Dépiler": names the queue, takes the user's instruction for every ticket and the pace, then starts the pilot.
struct PilotSheet: View {
  @Bindable var model: IDEModel
  @FocusState private var focus: Bool
  var body: some View {
    let draft = Binding(get: { model.pilotDraft ?? .init(name: "", query: "", topics: []) }, set: { model.pilotDraft = $0 })
    ZStack {
      Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { model.pilotDraft = nil }
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          PilotIcon()
          Text(tr("Dépiler %d tickets", draft.wrappedValue.topics.count)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.bright)
          Spacer()
          Text(draft.wrappedValue.query).font(.mono(11.5)).foregroundStyle(Ink.faint).lineLimit(1)
        }
        TextField(tr("Nom"), text: draft.name).textFieldStyle(.plain).font(.system(size: 13.5, weight: .medium))
          .padding(.horizontal, 10).frame(height: 32)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.line))
        ZStack(alignment: .topLeading) {
          if draft.wrappedValue.text.isEmpty {
            Text(tr("La consigne pour chaque ticket, ex. « Corrige si c’est simple, sinon explique-moi pourquoi. Une PR par ticket. »"))
              .font(.system(size: 13.5)).foregroundStyle(Ink.faint).padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
          }
          TextEditor(text: draft.text).font(.system(size: 13.5)).scrollContentBackground(.hidden).focused($focus)
        }
        .padding(6).frame(height: 110)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focus ? Ink.blue.opacity(0.45) : Ink.line))
        HStack(spacing: 10) {
          Text(tr("Agents à la fois, au plus")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
          Picker("", selection: draft.parallel) { Text("1").tag(1); Text("2").tag(2); Text("3").tag(3); Text("4").tag(4) }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200)
          Spacer()
        }
        Text(tr("Le pilote repère la zone de code de chaque ticket et te propose un plan par vagues : en parallèle seulement ce qui ne se touche pas. Il ne lance rien avant ton go, ne clôt aucun ticket et n’écrit pas dans Notion."))
          .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          Spacer()
          Button(tr("Annuler")) { model.pilotDraft = nil }.buttonStyle(.plain).foregroundStyle(Ink.muted).padding(.horizontal, 10)
          Button { model.launchPilot() } label: {
            HStack(spacing: 8) { Text(tr("Lancer le pilote")); Text("⌘↵").font(.system(size: 11.5, weight: .medium)).opacity(0.75) }
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.onAccent)
              .padding(.horizontal, 14).frame(height: 32)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.blue))
          }
          .buttonStyle(.plain)
          .disabled(draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .opacity(draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
        }
      }
      .padding(20)
      .frame(width: 520)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
      .demoAnchor("pilot-sheet")
      .onAppear { DispatchQueue.main.async { focus = true } }
    }
  }
}

// ⇧⌘L: a reminder in one line, read back live before ↵ ("Demain 10:00 · Lancer le backfill").
struct RemindSheet: View {
  @Bindable var model: IDEModel
  @FocusState private var focus: Bool
  var body: some View {
    let draft = Binding(get: { model.remindDraft ?? .init(topic: 0, line: "") }, set: { model.remindDraft = $0 })
    let d = draft.wrappedValue
    let t = model.topics.first { $0.id == d.topic }
    let merged = t?.prs.contains { $0.state == "merged" } == true
    ZStack(alignment: .top) {
      Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { model.remindDraft = nil }
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 10) {
          Icon(.clock, size: 17, line: 1.45).foregroundStyle(Ink.muted)
          TextField("", text: draft.line, prompt: Text(merged ? tr("en prod : lancer le backfill") : tr("demain 10h relancer Sacha")).foregroundColor(Ink.faint))
            .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(Ink.bright).focused($focus)
        }
        .padding(.horizontal, 16).frame(height: 52)
        Rectangle().fill(Ink.line).frame(height: 1)
        HStack(spacing: 8) {
          if let r = d.parsed {
            Text(r.preview()).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text).lineLimit(1)
          } else {
            Text(d.line.isEmpty ? tr("Quand, puis quoi : « demain 10h … », « lundi … », « dans 2h … », « en prod : … »") : tr("Quand ? « demain », « lundi 14h », « le 22/12 », « en prod »"))
              .font(.system(size: 12.5)).foregroundStyle(Ink.faint).lineLimit(1)
          }
          Spacer(minLength: 8)
          if let t { Text(verbatim: "#\(t.id)").font(.mono(11)).foregroundStyle(Ink.faint) }
          Kbd("↵")
        }
        .padding(.horizontal, 16).frame(height: 38)
        if d.parsed?.kind == "wait" {
          Text(tr("Rangé dans « En attente de quelqu’un ». À la date de relance, il revient dans À moi : « Relancer … ? »."))
            .font(.system(size: 11.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        if d.parsed?.kind == "prod" {
          Text(tr("Vérifié les jours ouvrés à partir de 10 h : le ticket revient dès que ses PR mergées sont dans la version en prod."))
            .font(.system(size: 11.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
      }
      .frame(width: 560)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
      .padding(.top, 120)
      .onAppear { DispatchQueue.main.async { focus = true } }
    }
  }
}

// An analyse or a fix about to start: the user's context on the ticket, kept and given to every agent started on it.
struct LaunchSheet: View {
  @Bindable var model: IDEModel
  @FocusState private var focus: Bool
  var body: some View {
    let draft = Binding(get: { model.launchDraft ?? .init(topic: 0, kind: "fix", text: "") }, set: { model.launchDraft = $0 })
    let d = draft.wrappedValue
    let fix = d.kind == "fix"
    let title = model.topics.first { $0.id == d.topic }?.bareTitle ?? ""
    let empty = d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    ZStack {
      Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { model.launchDraft = nil }
      VStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 4) {
          Text(fix ? tr("Lancer le fix") : tr("Lancer l’analyse")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.bright)
          HStack(spacing: 6) {
            Text(verbatim: "#\(d.topic)").font(.mono(11.5)).foregroundStyle(Ink.faint)
            Text(title).font(.system(size: 12.5)).foregroundStyle(Ink.muted).lineLimit(1)
          }
        }
        ZStack(alignment: .topLeading) {
          if d.text.isEmpty {
            Text(tr("Du contexte en plus ? ex. « Regarde RecordField, pas le backend. Sacha l’a reproduit sur Safari. »"))
              .font(.system(size: 13.5)).foregroundStyle(Ink.faint).padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
          }
          TextEditor(text: draft.text).font(.system(size: 13.5)).scrollContentBackground(.hidden).focused($focus)
        }
        .padding(6).frame(height: 120)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focus ? Ink.blue.opacity(0.45) : Ink.line))
        Text(tr("Gardé sur le ticket, dans l’inbox seulement (jamais dans Notion) : chaque agent lancé sur ce ticket le reçoit, la discussion et ceux d’un pilote compris."))
          .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          Spacer()
          Button(tr("Annuler")) { model.launchDraft = nil }.buttonStyle(.plain).foregroundStyle(Ink.muted).padding(.horizontal, 10)
          Button { model.confirmLaunch() } label: {
            HStack(spacing: 8) { Text(fix ? tr("Lancer le fix") : tr("Lancer l’analyse")); Text(empty ? "↵" : "⌘↵").font(.system(size: 11.5, weight: .medium)).opacity(0.75) }
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.onAccent)
              .padding(.horizontal, 14).frame(height: 32)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.blue))
          }
          .buttonStyle(.plain)
        }
      }
      .padding(20)
      .frame(width: 520)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
      .demoAnchor("launch")
      .onAppear { DispatchQueue.main.async { focus = true } }
    }
  }
}

// The user's context on the ticket, in its side column: free text on the column's grid, no box until they write in it;
// saved as they type (a pause), given to every agent started on it.
struct NoteField: View {
  @Bindable var model: IDEModel
  var topic: Int
  @State private var text = ""
  @State private var loaded = false
  @State private var hover = false
  @FocusState private var focus: Bool
  var body: some View {
    SideSection(tr("Contexte pour les agents")) {
      TextField("", text: $text, prompt: Text(tr("Ce que tout agent sur ce ticket doit savoir…")).foregroundColor(Ink.faint), axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineSpacing(2).lineLimit(1...12).focused($focus)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(focus ? Ink.bg : hover ? Ink.fill : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(focus ? Ink.blue.opacity(0.45) : .clear))
        .onHover { hover = $0 }
        .padding(.horizontal, -8)
    }
    .task(id: topic) {
      loaded = false
      await model.loadNote(topic)
      text = model.notes[topic] ?? ""
      loaded = true
    }
    .task(id: text) {
      guard loaded, text.trimmingCharacters(in: .whitespacesAndNewlines) != (model.notes[topic] ?? "") else { return }
      try? await Task.sleep(for: .milliseconds(700))
      guard !Task.isCancelled else { return }
      await model.saveNote(topic, text)
    }
    .onChange(of: model.notes[topic]) { _, new in if !focus, let new, new != text { text = new } } // set from the launch sheet
  }
}

// The right column beside a ticket drafter: what it does and what it will not do.
struct DraftInspector: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(tr("Brouillon de tickets")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
      Text(tr("L’agent découpe ton texte en un ticket par sujet, choisit la base, cherche les tickets ouverts qui ressemblent et te montre un brouillon numéroté. Modifie-le en lui répondant : il ne crée rien dans Notion avant ton go."))
        .font(.system(size: 12.5)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
      Spacer()
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Ink.side)
  }
}

// ⌘N: a title makes one ticket in the chosen base; a pasted text goes to Crew, which drafts the tickets.
struct NewTicketSheet: View {
  @Bindable var model: IDEModel
  @FocusState private var focus: Bool
  var body: some View {
    let draft = Binding(get: { model.ticketDraft ?? .init() }, set: { model.ticketDraft = $0 })
    let text = draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let cut = NewTicket.isDraft(text)
    let ready = !text.isEmpty && (cut || draft.wrappedValue.base != nil)
    ZStack {
      Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { model.ticketDraft = nil }
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Image(systemName: "square.and.pencil").font(.system(size: 14)).foregroundStyle(Ink.blue)
          Text(cut ? tr("Découper en tickets") : tr("Nouveau ticket")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.bright)
          Spacer()
        }
        ZStack(alignment: .topLeading) {
          if draft.wrappedValue.text.isEmpty {
            Text(tr("Le titre du ticket. Ou colle un texte (un fil Slack, un compte rendu) pour le découper en tickets."))
              .font(.system(size: 13.5)).foregroundStyle(Ink.faint).padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
          }
          TextEditor(text: draft.text).font(.system(size: 13.5)).scrollContentBackground(.hidden).focused($focus)
        }
        .padding(6).frame(height: cut ? 180 : 76)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focus ? Ink.blue.opacity(0.45) : Ink.line))
        if !cut {
          HStack(spacing: 10) {
            Text(tr("Base")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
            if model.bases.isEmpty {
              Text(tr("Chargement des bases…")).font(.system(size: 12.5)).foregroundStyle(Ink.faint)
            } else {
              Picker("", selection: draft.base) {
                ForEach(model.bases) { b in Text(b.title).tag(Optional(b.id)) }
              }
              .labelsHidden().fixedSize()
            }
            Spacer()
          }
        }
        Text(cut
          ? tr("Crew fait un ticket par sujet, cherche les doublons et te montre un brouillon dans sa conversation. Rien n’est créé dans Notion sans ton go.")
          : tr("Créé dans Notion à ton nom, il arrive dans « À faire ». Plusieurs lignes : Crew les découpe en tickets."))
          .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          Spacer()
          Button(tr("Annuler")) { model.ticketDraft = nil }.buttonStyle(.plain).foregroundStyle(Ink.muted).padding(.horizontal, 10)
          Button { model.submitNewTicket() } label: {
            HStack(spacing: 8) { Text(cut ? tr("Préparer les tickets") : tr("Créer le ticket")); Text("⌘↵").font(.system(size: 11.5, weight: .medium)).opacity(0.75) }
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.onAccent)
              .padding(.horizontal, 14).frame(height: 32)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.blue))
          }
          .buttonStyle(.plain)
          .disabled(!ready).opacity(ready ? 1 : 0.5)
        }
      }
      .padding(20)
      .frame(width: 520)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
      .onAppear { DispatchQueue.main.async { focus = true } }
    }
  }
}
