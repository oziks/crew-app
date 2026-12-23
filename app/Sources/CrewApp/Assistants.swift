import AppKit
import CrewCore
import CrewUI
import SwiftUI

// The user's conversations with Crew (direction « Fils »): the Crew pill stays the only way in, with no tab; the
// assistant's page lists the conversations on its left, the one on screen in the middle, the day's brief on the right.
// ⌘J the last used, ⇧⌘J a new one (the empty one if there is one), ⌥⌘↑↓ the one above or below, ⌘⌫ archives,
// « Archivées » reopens. Nothing ends by the clock: a new day shows a band, the brief goes with the next message.

extension CrewModel {
  // Open conversations, the last used first; then the archived ones, the same way.
  var assistants: [EngineAgent] {
    agents.filter { $0.kind == "assistant" && $0.status != "ended" }.sorted(by: Self.lastUsed)
  }
  var archivedAssistants: [EngineAgent] {
    agents.filter { $0.kind == "assistant" && $0.status == "ended" }.sorted(by: Self.lastUsed)
  }
  static func lastUsed(_ a: EngineAgent, _ b: EngineAgent) -> Bool {
    let x = a.lastDate ?? a.startedDate ?? .distantPast, y = b.lastDate ?? b.startedDate ?? .distantPast
    return x == y ? a.id > b.id : x > y
  }

  // The conversation on screen, if the assistant is in front.
  var visibleConversation: Int? { if case .pilot(let id) = page, isAssistant(page) { return id }; return nil }

  func conversationTitle(_ a: EngineAgent) -> String { Conversations.title(a.label) }

  // Written to at least once: an empty one is reused rather than piled up.
  func written(_ a: EngineAgent) -> Bool { a.label != nil || a.lastSeq > 2 }

  // ⇧⌘J: a fresh conversation, or the empty one already there; the day's brief goes with its first message.
  func newAssistant() {
    if let blank = assistants.first(where: { !written($0) && $0.status == "input" }) { openConversation(blank.id); return }
    let text = brief.text
    Task {
      do {
        let id = try await engine.newAssistant(brief: text)
        await refreshAgents()
        openConversation(id)
      } catch { fail(error.localizedDescription) }
    }
  }

  func openConversation(_ id: Int) { open(page: .pilot(id)); focusComposer += 1 }

  // ⌥⌘↑ ⌥⌘↓ on the assistant: the conversation above or below in its list (the archived ones after the open ones).
  func stepAssistant(_ d: Int) {
    guard case .pilot(let id) = page, isAssistant(page) else { return }
    let list = assistants + (showArchived ? archivedAssistants : [])
    guard let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + d) else { return }
    open(page: .pilot(list[i + d].id))
  }

  // ⌘⌫: out of the list, its session kept; ⌘Z or « Archivées » brings it back. The next one comes in front.
  func archiveConversation(_ id: Int) {
    guard let a = agent(id), a.status != "ended" else { return }
    let name = conversationTitle(a)
    if a.status == "working" { fail(tr("Crew répond encore : archive « %@ » une fois sa réponse finie", name)); return }
    let next = assistants.first { $0.id != id }
    Task {
      do {
        try await engine.archiveAssistant(id)
        await refreshAgents()
        if page == .pilot(id) { if let next { open(page: .pilot(next.id)) } else { openAssistant() } }
        flash(tr("« %@ » archivée", name), undo: { [weak self] in self?.reopenConversation(id) })
      } catch { fail(tr("Archiver « %@ » a échoué : %@", name, error.localizedDescription)) }
    }
  }

  // Back in the list and in front; its next message resumes its own session.
  func reopenConversation(_ id: Int) {
    guard let a = agent(id) else { return }
    Task {
      do {
        try await engine.reopenAssistant(id)
        await refreshAgents()
        openConversation(id)
        flash(tr("« %@ » rouverte", conversationTitle(a)))
      } catch { fail(tr("Rouvrir a échoué : %@", error.localizedDescription)) }
    }
  }

  // One line, in the list: the user's name stays, Crew no longer renames it.
  func renameConversation(_ id: Int, _ title: String) {
    renaming = nil
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, t != agent(id).map(conversationTitle) else { return }
    Task {
      do { try await engine.renameAssistant(id, t); await refreshAgents() }
      catch { fail(tr("Renommer a échoué : %@", error.localizedDescription)) }
    }
  }

  // ⌘K: the conversations' own actions (each conversation is found by its name among the agents).
  var crewHits: [Palette.Hit] {
    var hits = [Palette.Hit(id: "action:crew:new", target: .action("crew:new"), title: tr("Nouvelle conversation avec Crew"), detail: "Crew", symbol: "square.and.pencil", key: "⇧⌘J")]
    if case .pilot(let id) = page, let a = agent(id), a.kind == "assistant" {
      hits.append(Palette.Hit(id: "action:crew:rename", target: .action("crew:rename"), title: tr("Renommer la conversation"), detail: "Crew", symbol: "pencil", key: ""))
      hits.append(a.status == "ended"
        ? Palette.Hit(id: "action:crew:reopen", target: .action("crew:reopen"), title: tr("Rouvrir la conversation"), detail: "Crew", symbol: "tray.and.arrow.up", key: "")
        : Palette.Hit(id: "action:crew:archive", target: .action("crew:archive"), title: tr("Archiver la conversation"), detail: "Crew", symbol: "archivebox", key: "⌘⌫"))
    }
    return hits
  }

  // A conversation action from ⌘K; false: not one.
  func performCrew(_ action: String) -> Bool {
    guard action.hasPrefix("crew:") else { return false }
    paletteOpen = false
    let shown: Int? = { if case .pilot(let id) = page, isAssistant(page) { return id }; return nil }()
    switch action {
    case "crew:new": newAssistant()
    case "crew:rename": if let shown { showArchived = showArchived || agent(shown)?.status == "ended"; renaming = shown }
    case "crew:archive": if let shown { archiveConversation(shown) }
    case "crew:reopen": if let shown { reopenConversation(shown) }
    default: return false
    }
    return true
  }
}

// MARK: the list

struct ConversationList: View {
  @Bindable var model: CrewModel
  var current: Int
  var body: some View {
    let list = model.assistants
    let archived = model.archivedAssistants
    let groups = Dictionary(grouping: list) { Conversations.group($0.lastDate ?? $0.startedDate) }
    VStack(alignment: .leading, spacing: 0) {
      NewConversationRow { model.newAssistant() }.padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 8)
      ScrollViewReader { scroll in
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(Conversations.groups, id: \.self) { g in
              if let items = groups[g] {
                VStack(alignment: .leading, spacing: 1) {
                  GroupTitle(text: tr(g))
                  ForEach(items) { a in ConversationRow(model: model, agent: a, active: a.id == current).id(a.id) }
                }
              }
            }
            if !archived.isEmpty {
              VStack(alignment: .leading, spacing: 1) {
                Button { model.showArchived.toggle() } label: {
                  HStack(spacing: 5) {
                    Icon(model.showArchived ? .chevronDown : .chevronRight, size: 12, line: 1.5)
                    Text(tr("Archivées")).font(.system(size: 11.5, weight: .semibold))
                    Text(verbatim: "\(archived.count)").font(.system(size: 11.5))
                  }
                  .foregroundStyle(Ink.faint).padding(.horizontal, 10).padding(.bottom, 3).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.showArchived ? tr("Replier les conversations archivées") : tr("Voir les conversations archivées"))
                if model.showArchived {
                  ForEach(archived) { a in ConversationRow(model: model, agent: a, active: a.id == current).id(a.id) }
                }
              }
            }
          }
          .padding(.horizontal, 10).padding(.bottom, 14)
        }
        .scrollIndicators(.never)
        .onChange(of: current) { withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(current) } }
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .onAppear { if model.agent(current)?.status == "ended" { model.showArchived = true } }
    .onChange(of: current) { if model.agent(current)?.status == "ended" { model.showArchived = true } }
  }

  struct GroupTitle: View {
    var text: String
    var body: some View {
      Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.faint).padding(.horizontal, 10).padding(.bottom, 3)
    }
  }
}

struct NewConversationRow: View {
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Icon(.squarePen, size: 15, line: 1.4).foregroundStyle(Ink.muted)
        Text(tr("Nouvelle conversation")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text).lineLimit(1)
        Spacer(minLength: 4)
        Text("⇧⌘J").font(.system(size: 11)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 10).frame(height: 30)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fill : .clear))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.line))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(tr("Nouvelle conversation avec Crew") + "  ⇧⌘J")
    .accessibilityLabel(tr("Nouvelle conversation"))
  }
}

struct ConversationRow: View {
  @Bindable var model: CrewModel
  var agent: EngineAgent
  var active: Bool
  @State private var hover = false
  @State private var name = ""
  @FocusState private var editing: Bool
  var body: some View {
    let archived = agent.status == "ended"
    let cards = agent.openProposals.count
    VStack(alignment: .leading, spacing: 2) {
      if model.renaming == agent.id {
        // One line: ↵ keeps it, Esc leaves the name as it was.
        TextField("", text: $name, prompt: Text(tr("Nom de la conversation")).foregroundColor(Ink.faint))
          .textFieldStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.bright)
          .padding(.horizontal, 6).padding(.vertical, 3).padding(.horizontal, -6)
          .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.bg).padding(.horizontal, -6))
          .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Ink.selStroke).padding(.horizontal, -6))
          .focused($editing)
          .onSubmit { model.renameConversation(agent.id, name) }
          .onExitCommand { model.renaming = nil }
          .onAppear { name = model.conversationTitle(agent); DispatchQueue.main.async { editing = true } }
          .onChange(of: editing) { if !editing, model.renaming == agent.id { model.renameConversation(agent.id, name) } }
      } else {
        Text(model.conversationTitle(agent)).font(.system(size: 12.5, weight: active ? .semibold : .medium))
          .foregroundStyle(archived ? Ink.faint : active ? Ink.bright : Ink.text).lineLimit(1)
      }
      HStack(spacing: 5) {
        if agent.status == "working" { LiveDot(color: AgentLook.color("working"), live: true).frame(width: 6); Text(tr("répond…")) }
        else if cards > 0 && !archived {
          Circle().fill(Ink.blue).frame(width: 6, height: 6)
          Text(cards == 1 ? tr("1 à décider") : tr("%d à décider", cards)).foregroundStyle(Ink.blueLight)
        }
        Text(Conversations.when(agent.lastDate ?? agent.startedDate)).monospacedDigit()
      }
      .font(.system(size: 11)).foregroundStyle(Ink.faint)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? Ink.fillStrong : hover ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(count: 2) { model.openConversation(agent.id); model.renaming = agent.id }
    .onTapGesture { if model.renaming != agent.id { model.openConversation(agent.id) } }
    .help(model.conversationTitle(agent))
    .contextMenu {
      Button(tr("Renommer")) { model.renaming = agent.id }
      if archived { Button(tr("Rouvrir")) { model.reopenConversation(agent.id) } }
      else { Button(tr("Archiver") + "  ⌘⌫") { model.archiveConversation(agent.id) } }
    }
  }
}

// MARK: the band above a conversation

// One calm line at a time, never an automatic change: an archived conversation (reopen it), a long one (a fresh one
// reads better), a new day (the brief goes with the next message, the context stays). Each with its one button.
struct ConversationBand: View {
  @Bindable var model: CrewModel
  var agent: EngineAgent
  var body: some View {
    if let band = Conversations.band(archived: agent.status == "ended", last: agent.lastDate, written: model.written(agent), tokens: agent.contextTokens) {
      CalmBand(icon: icon(band), head: head(band), line: line(band)) {
        if band == .archived { GhostButton(title: tr("Rouvrir"), key: "") { model.reopenConversation(agent.id) } }
        else { GhostButton(title: tr("Repartir à neuf"), key: "⇧⌘J") { model.newAssistant() } }
      }
    }
  }
  func icon(_ b: Conversations.Band) -> Lucide {
    switch b { case .archived: .archive; case .newDay: .sun; case .long: .messagesSquare }
  }
  func head(_ b: Conversations.Band) -> String {
    switch b { case .archived: tr("Archivée. "); case .newDay: tr("Nouvelle journée. "); case .long: tr("Conversation longue. ") }
  }
  func line(_ b: Conversations.Band) -> String {
    switch b {
    case .archived: return tr("Écrire ici la rouvre, avec son contexte.")
    case .newDay: return tr("Ton récap partira avec ton prochain message, le contexte reste.")
    case .long(let k): return tr("Environ %d k tokens de contexte : une nouvelle repart plus nette.", k)
    }
  }
}

// The band's look, shared by a conversation's and a ticket agent's: its mark, a bold head, a muted line, its gesture.
struct CalmBand<Action: View>: View {
  var icon: Lucide
  var dot: Color? = nil // an agent's state instead of the mark
  var head: String
  var line: String
  @ViewBuilder var action: () -> Action
  var body: some View {
    HStack(spacing: 10) {
      if let dot { Circle().fill(dot).frame(width: 7, height: 7).frame(width: 15) }
      else { Icon(icon, size: 15, line: 1.4).foregroundStyle(Ink.muted) }
      (Text(head).foregroundColor(Ink.bright).fontWeight(.semibold) + Text(line).foregroundColor(Ink.muted))
        .font(.system(size: 12.5)).lineLimit(1)
      Spacer(minLength: 8)
      action()
    }
    .padding(.horizontal, 16).frame(height: 44)
    .background(Ink.side)
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
    .demoAnchor("band")
  }
}

// Above a ticket agent's transcript: a long session (a fresh agent, seeded with a recap of this one, on the user's gesture
// only), else the CI of its PR that Crew watches while it waits (it ended its turn, Crew wakes it when the CI finishes),
// else where it is at rest (AgentWhere): one band, one line at a time.
struct AgentBand: View {
  @Bindable var model: CrewModel
  var agent: EngineAgent
  var body: some View {
    let prs = agent.topicId.flatMap { id in model.topics.first { $0.id == id } }?.prs ?? []
    if let band = Conversations.agentBand(kind: agent.kind, status: agent.status, tokens: agent.contextTokens, prs: prs) {
      switch band {
      case .long(let k):
        CalmBand(icon: .messagesSquare, head: tr("Session longue. "), line: tr("Environ %d k tokens de contexte : un agent neuf reprend avec un résumé.", k)) {
          GhostButton(title: tr("Repartir à neuf"), key: "") { model.freshAgent(agent.id) }
            .disabled(agent.status == "working")
            .help(agent.status == "working" ? tr("Une fois son tour fini") : tr("Un nouvel agent sur ce ticket, dans le même worktree, avec un résumé de cette session"))
        }
      case .ciWatched(let n):
        CalmBand(icon: .gitPullRequest, head: tr("CI en cours. "), line: tr("Crew surveille #%d et réveille l’agent quand elle finit ou qu’une review arrive.", n)) { EmptyView() }
      }
    } else if ["fix", "chat", "analyse"].contains(agent.kind), !["ended", "preparing", "working"].contains(agent.status) {
      // Else where it is, so the user never asks « tu en es où ? »: its state, its Suite or the card it waits on. Not while
      // it works: the spinner under the conversation says it then.
      let w = model.whereIs(agent)
      CalmBand(icon: .gitPullRequest, dot: model.whereColor(w), head: w.head + ". ", line: w.detail ?? "") { EmptyView() }
    }
  }
}

