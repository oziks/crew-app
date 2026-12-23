import AppKit
import InboxCore
import InboxUI
import SwiftUI

// ⌘K (or ⌘F), from anywhere: go to or do anything. The open ticket's actions and the recent tabs with nothing typed;
// typed, the panel's search over tickets, plus agents, PRs, spaces and settings (InboxCore Palette). ↑↓ choose, ↵
// opens in front, ⌘↵ opens behind, ⇥ completes a filter, Esc closes.
extension IDEModel {
  enum PaletteRow: Identifiable {
    case suggestion(Suggestion)
    case hit(Palette.Hit)
    var id: String {
      switch self { case .suggestion(let s): "s:" + s.id; case .hit(let h): h.id }
    }
  }
  struct PaletteSection: Identifiable { var title: String; var rows: [PaletteRow]; var id: String { title } }

  // A filter being typed (pr: → its values): offered above the results, ⇥ completes it.
  var paletteSuggestions: [Suggestion] {
    let q = paletteQuery
    guard !q.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    return Array(SearchQuery.suggestions(for: q, topics: topics).prefix(5))
  }

  var paletteSections: [PaletteSection] {
    let filters = paletteSuggestions
    let groups = Palette.groups(query: paletteQuery, actions: paletteActionHits, recent: recentHits, topics: topics,
                                agents: paletteAgents, spaces: Self.spacePlaces, settings: Self.settingsPlaces)
    return (filters.isEmpty ? [] : [PaletteSection(title: tr("Filtres"), rows: filters.map { .suggestion($0) })])
      + groups.map { PaletteSection(title: $0.title, rows: $0.hits.map { .hit($0) }) }
  }

  var paletteRows: [PaletteRow] { paletteSections.flatMap(\.rows) }

  // Where the cursor starts: the first result, a filter only when nothing else answers (⇥ completes it anyway).
  var paletteFirst: Int { paletteRows.firstIndex { if case .hit = $0 { return true }; return false } ?? 0 }

  var paletteActionHits: [Palette.Hit] {
    paletteActions.map { Palette.Hit(id: "action:" + $0.id, target: .action($0.id), title: $0.label, detail: $0.group, symbol: $0.symbol, key: $0.key) }
      + crewHits
  }

  // The tabs the user was on last, the one in front left out; the others after them, in the bar's order.
  var recentHits: [Palette.Hit] {
    var seen = Set<Page>()
    return (recentPages + pages).filter { p in p != page && pages.contains(p) && exists(p) && !isAssistant(p) && seen.insert(p).inserted }
      .prefix(8).map(pageHit)
  }

  func pageHit(_ p: Page) -> Palette.Hit {
    switch p {
    case .ticket(let id):
      let t = topics.first { $0.id == id }
      return Palette.Hit(id: "tab:" + p.key, target: .ticket(id), title: t?.bareTitle ?? "#\(id)",
                         detail: ["#\(id)", t?.notionStatus ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), kind: "Ticket", symbol: "doc.text")
    case .pilot(let id):
      let a = agent(id)
      return Palette.Hit(id: "tab:" + p.key, target: .pilot(id), title: pageTitle(p), detail: a.map(stateLabel) ?? "",
                         kind: a?.kind == "tickets" ? tr("Brouillon") : tr("Pilote"), symbol: "point.3.connected.trianglepath.dotted")
    case .space(let s):
      return Palette.Hit(id: "tab:" + p.key, target: .space(s.rawValue), title: pageTitle(p), kind: tr("Espace"), symbol: s.symbol)
    case .settings:
      return Palette.Hit(id: "tab:" + p.key, target: .settings(nil), title: tr("Réglages"), kind: tr("Réglage"), symbol: "gearshape")
    case .network:
      return Palette.Hit(id: "tab:" + p.key, target: .space("network"), title: "Network", kind: tr("Espace"), symbol: "circle.hexagonpath")
    }
  }

  // Every agent by its name, Crew's conversations too, the ended (archived) ones after the live ones, to read them again.
  var paletteAgents: [Palette.AgentEntry] {
    agents.map { a in
      Palette.AgentEntry(id: a.id, topicId: a.topicId, kind: a.kind, name: a.kind == "assistant" ? conversationTitle(a) : title(a),
                         state: a.kind == "assistant" ? (a.status == "ended" ? tr("archivée") : Conversations.when(a.lastDate ?? a.startedDate)) : stateLabel(a),
                         live: a.status != "ended")
    }
  }

  static var spacePlaces: [Palette.Place] { Scope.allCases.map { s in
    let words: [Scope: String] = [.waiting: "t'attend attend waiting", .later: "rappels later reminders", .prs: "pull requests",
                                  .pilots: "piloter depiler pilots queue", .drafts: "nouveaux tickets drafts new"]
    return Palette.Place(target: .space(s.rawValue), title: s.title, detail: s.isTickets ? "Tickets" : "",
                         words: (s.isTickets ? "tickets " : "") + (words[s] ?? ""), symbol: s.symbol)
  } + [Palette.Place(target: .space("network"), title: "Network", detail: "", words: "reseau graphe live agents carte network graph map", symbol: "circle.hexagonpath")] }

  // The settings' tab, its groups and sections, by their titles on the page (InboxCore SettingsMap).
  static var settingsPlaces: [Palette.Place] { SettingsMap.places }

  // A ticket's state as the rows' dot; an agent's as its tab's.
  func paletteDot(_ h: Palette.Hit) -> Color? {
    switch h.target {
    case .ticket(let id): stateColor(id)
    case .agent(let id), .pilot(let id): agent(id).map { stateColor($0) }
    default: nil
    }
  }

  func paletteQueryChanged() { paletteIndex = paletteFirst }

  func handlePalette(_ e: NSEvent, _ mods: NSEvent.ModifierFlags) -> Bool {
    let rows = paletteRows
    switch e.keyCode {
    case 125: if !rows.isEmpty { paletteIndex = (paletteIndex + 1) % rows.count }; return true
    case 126: if !rows.isEmpty { paletteIndex = (paletteIndex - 1 + rows.count) % rows.count }; return true
    case 36, 76:
      if rows.indices.contains(paletteIndex) { choose(rows[paletteIndex], front: !mods.contains(.command)) }
      return true
    case 48: // ⇥: the filter under the cursor, else the first one offered
      let pick = rows.indices.contains(paletteIndex) ? rows[paletteIndex] : nil
      if case .suggestion(let s)? = pick { complete(s) } else if let s = paletteSuggestions.first { complete(s) }
      return true
    case 53: paletteOpen = false; return true
    default: return false // typing filters
    }
  }

  func complete(_ s: Suggestion) {
    paletteQuery = s.query
    paletteIndex = paletteFirst
  }

  // ↵ brings the result to the front; ⌘↵ adds its tab and leaves the front where it is.
  func choose(_ row: PaletteRow, front: Bool = true) {
    let h: Palette.Hit
    switch row {
    case .suggestion(let s): complete(s); return
    case .hit(let hit): h = hit
    }
    paletteOpen = false
    let p: Page
    switch h.target {
    case .action(let id):
      if performCrew(id) { return }
      if let a = paletteActions.first(where: { $0.id == id }) { perform(a) }
      return
    case .ticket(let id): aimAtRequest(id); p = .ticket(id)
    case .pilot(let id): p = .pilot(id)
    case .agent(let id):
      guard let a = agent(id) else { return }
      guard let t = a.topicId else { p = .pilot(id); break }
      if front { reveal(a); return }
      pendingAgent[t] = id
      p = .ticket(t)
    case .space("network"):
      p = .network
    case .space(let raw):
      guard let s = Scope(rawValue: raw) else { return }
      if front { setScope(s); return }
      if s.isTickets, spaces[.new] == nil { spaces[.new] = SpaceState(scope: s) }
      p = .space(s.space)
    case .settings(let section):
      settingsAnchor = section
      p = .settings
    }
    if front { open(page: p); return }
    let already = pages.contains(p) || page == p
    place(p)
    flash(already ? tr("Déjà ouvert : %@", pageTitle(p)) : tr("Ouvert derrière : %@", pageTitle(p)))
  }
}

struct CommandPalette: View {
  @Bindable var model: IDEModel
  @FocusState private var focused: Bool
  @State private var height: CGFloat = 200
  var body: some View {
    let sections = model.paletteSections
    ZStack(alignment: .top) {
      Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { model.paletteOpen = false }
      VStack(spacing: 0) {
        HStack(spacing: 9) {
          Icon(.search, size: 15, line: 1.6).foregroundStyle(Ink.faint)
          TextField("", text: $model.paletteQuery, prompt: Text(prompt).foregroundColor(Ink.faint))
            .textFieldStyle(.plain).font(.system(size: 14.5)).focused($focused)
            .onChange(of: model.paletteQuery) { model.paletteQueryChanged() }
        }
        .padding(.horizontal, 15).frame(height: 48)
        Divider().overlay(Ink.line)
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: 1) {
              if sections.isEmpty {
                Text(model.paletteQuery.isEmpty ? tr("Rien à proposer ici.") : tr("Rien pour « %@ »", model.paletteQuery))
                  .font(.system(size: 12.5)).foregroundStyle(Ink.faint).padding(.horizontal, 10).frame(height: 34)
              }
              let starts = Self.starts(sections)
              ForEach(Array(sections.enumerated()), id: \.element.id) { n, section in
                Text(section.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
                  .padding(.horizontal, 10).padding(.top, n == 0 ? 4 : 10).padding(.bottom, 3)
                ForEach(Array(section.rows.enumerated()), id: \.element.id) { j, row in
                  let i = starts[n] + j
                  PaletteRowView(model: model, row: row, selected: i == model.paletteIndex)
                    .id(i)
                    .onTapGesture { model.choose(row) }
                    .onHover { if $0 { model.paletteIndex = i } }
                }
              }
            }
            .padding(6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
          }
          .scrollIndicators(.never)
          .onChange(of: model.paletteIndex) { proxy.scrollTo(model.paletteIndex) }
        }
        .frame(height: min(height, 440)) // as tall as its lines, up to 440
      }
      .frame(width: 640)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
      .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
      .demoAnchor("palette")
      .padding(.top, 96)
    }
    .onAppear { model.searchFocused = false; DispatchQueue.main.async { focused = true } }
  }

  var prompt: String {
    model.target.map { tr("Actions sur #%d, ticket, agent, PR, espace…", $0.id) } ?? tr("Ticket, agent, PR, espace, réglage…")
  }

  static func starts(_ sections: [IDEModel.PaletteSection]) -> [Int] {
    var out: [Int] = [], n = 0
    for s in sections { out.append(n); n += s.rows.count }
    return out
  }
}

// One result: its mark, its title, one grey detail, its kind on the right (a dot for a state), as the dock's rows.
// The words typed are in bold. Only the row under the cursor says its keys.
struct PaletteRowView: View {
  var model: IDEModel
  var row: IDEModel.PaletteRow
  var selected: Bool
  var body: some View {
    let f = fields
    HStack(spacing: 10) {
      Image(systemName: f.symbol).font(.system(size: 12.5)).foregroundStyle(selected ? Ink.text : Ink.muted).frame(width: 18)
      HStack(spacing: 8) {
        Text(marked(f.title, mono: f.mono)).foregroundStyle(Ink.bright).lineLimit(1)
        if !f.detail.isEmpty {
          Text(marked(f.detail, size: 12)).foregroundStyle(Ink.faint).lineLimit(1).layoutPriority(-1)
        }
      }
      Spacer(minLength: 12)
      if let dot = f.dot { Circle().fill(dot).frame(width: 6, height: 6) }
      if !f.kind.isEmpty { Text(f.kind).font(.system(size: 11.5)).foregroundStyle(Ink.muted).fixedSize() }
      if !f.key.isEmpty { Kbd(f.key) }
      if selected {
        HStack(spacing: 5) {
          ForEach(f.hints, id: \.0) { key, word in
            Kbd(key)
            Text(word).font(.system(size: 11)).foregroundStyle(Ink.faint)
          }
        }
        .fixedSize()
        .padding(.leading, 4)
      }
    }
    .padding(.horizontal, 10).frame(height: 34)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Ink.highlight : .clear))
    .contentShape(Rectangle())
  }

  struct Fields {
    var symbol: String, title: String, detail: String, kind: String, key: String = "", mono = false
    var dot: Color?
    var hints: [(String, String)]
  }

  var fields: Fields {
    switch row {
    case .suggestion(let s):
      return Fields(symbol: "line.3.horizontal.decrease", title: s.label, detail: s.hint, kind: tr("Filtre"), mono: true, hints: [("⇥", tr("compléter"))])
    case .hit(let h):
      let opens: [(String, String)] = [("↵", tr("ouvrir")), ("⌘↵", tr("derrière"))]
      // The suggested step's own key is ↵: said by the hint on the row under the cursor, never twice.
      if case .action = h.target { return Fields(symbol: h.symbol, title: h.title, detail: h.detail, kind: "", key: h.key == "↵" ? "" : h.key, hints: [("↵", tr("faire"))]) }
      return Fields(symbol: h.symbol, title: h.title, detail: h.detail, kind: h.kind, dot: model.paletteDot(h), hints: opens)
    }
  }

  func marked(_ s: String, size: CGFloat = 13, mono: Bool = false) -> AttributedString {
    var out = AttributedString(s)
    out.font = mono ? .mono(size - 0.5, .medium) : .system(size: size)
    for r in Palette.marks(s, query: model.paletteQuery) {
      guard let a = AttributedString.Index(r.lowerBound, within: out), let b = AttributedString.Index(r.upperBound, within: out) else { continue }
      out[a..<b].font = mono ? .mono(size - 0.5, .bold) : .system(size: size, weight: .semibold)
      out[a..<b].foregroundColor = Ink.bright
    }
    return out
  }
}
