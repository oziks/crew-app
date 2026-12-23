import AppKit
import CrewCore
import CrewUI
import SwiftUI

// The screenshots the ticket's agents took in their test browsers, in one gallery: on the ticket's page (« Captures »)
// and in its side column (the last few). One component, two sizes; a click or Espace opens the viewer over the window.
// Nothing shows on a ticket without screenshots. The list is the engine's (GET /topics/:id/shots), read when the
// ticket opens and again on each new screenshot of its agents.

// The viewer's state: the ticket, the screenshot shown, and its scope: an agent's tab (its side column, its inline
// screenshots) opens its agent's only, ← → and the strip staying within them; the ticket's page, all of them (nil).
struct ShotViewing: Equatable { var topic: Int; var id: String; var agent: Int? = nil }

extension CrewModel {
  func loadShots(_ topic: Int) async {
    guard let list = try? await engine.shots(topic) else { return }
    if shots[topic] != list { shots[topic] = list }
  }

  func openViewer(topic: Int, id: String? = nil, agent: Int? = nil) {
    let list = ShotGallery.scoped(shots[topic] ?? [], agent: agent)
    guard let first = list.first else { return }
    viewer = ShotViewing(topic: topic, id: id.flatMap { i in list.contains { $0.id == i } ? i : nil } ?? first.id, agent: agent)
  }

  var viewedList: [Shot] { viewer.map { ShotGallery.scoped(shots[$0.topic] ?? [], agent: $0.agent) } ?? [] }
  var viewed: Shot? { viewer.flatMap { v in viewedList.first { $0.id == v.id } } }

  func stepViewer(_ delta: Int) {
    guard let v = viewer, let next = ShotGallery.step(viewedList, from: v.id, by: delta) else { return }
    viewer?.id = next
  }

  // An inline screenshot of a conversation: the same viewer, on it, within its agent's screenshots (read first if needed).
  func openViewer(agent id: Int, path: String) {
    guard let t = agent(id)?.topicId else { return }
    Task {
      if shots[t]?.contains(where: { $0.path == path }) != true { await loadShots(t) }
      if let s = shots[t]?.first(where: { $0.agentId == id && $0.path == path }) { openViewer(topic: t, id: s.id, agent: id) }
    }
  }

  // « Voir dans l'échange »: the agent's tab, its conversation at the moment of the screenshot; « Demandé : … », at
  // the message that started its turn (seq).
  func showInTranscript(_ s: Shot, at seq: Int? = nil) {
    viewer = nil
    guard let t = agent(s.agentId)?.topicId else { return }
    jump[s.agentId] = seq ?? s.seq
    open(page: .ticket(t))
    show(s.agentId)
  }

  // An agent's conversation at a moment (a notification's mark): its ticket's tab, the agent, scrolled to it.
  func showMoment(agent id: Int, seq: Int?) {
    guard let t = agent(id)?.topicId else { return }
    if let seq { jump[id] = seq }
    open(page: .ticket(t))
    show(id)
  }

  func loadNotices(_ topic: Int) async {
    if let n = try? await engine.notices(topic: topic), n != notices[topic] { notices[topic] = n }
  }
  func loadAgentNotices(_ agent: Int) async {
    if let n = try? await engine.notices(agent: agent), n != agentNotices[agent] { agentNotices[agent] = n }
  }

  // The agent that took it, by its tab's name (an agent no longer listed: from the shot's own fields).
  func shotAgent(_ s: Shot) -> String {
    if let a = agent(s.agentId) { return title(a) }
    return AgentNames.display(s.agentId, kind: s.kind, label: s.label, startedAt: s.at, custom: names[s.agentId])
  }

  func copyShot(_ s: Shot) { flash(ShotImages.copy(s.path) ? tr("Capture copiée") : tr("Capture introuvable")) }

  // The viewer's keys: ← → move, ↵ the conversation, ⌘C copies, ⌥⌘R the Finder, Esc or Espace close (as Quick Look).
  // Other plain keys stop here; ⌘ shortcuts it does not use go on to the menu (⌘Q).
  func handleViewer(_ e: NSEvent) -> Bool {
    let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
    guard let s = viewed else { viewer = nil; return false }
    let c = e.charactersIgnoringModifiers?.lowercased()
    switch e.keyCode {
    case 53, 49 where mods.isEmpty: viewer = nil
    case 123 where mods.isEmpty: stepViewer(-1)
    case 124 where mods.isEmpty: stepViewer(1)
    case 36, 76 where mods.isEmpty: showInTranscript(s)
    default:
      if mods == .command, c == "c" { copyShot(s); return true }
      if mods == .command, c == "w" { viewer = nil; return true }
      if mods == [.command, .option], e.keyCode == 15 { reveal(s.path); return true } // ⌥⌘R, by key position
      return mods.isEmpty || mods == .shift
    }
    return true
  }
}

// The gallery, in the ticket's page (full) or its side column (compact): a contact sheet, as Linear's attachments
// and GitHub's PR screenshots (the design review's other direction, a strip per agent, repeated the Agents list).
// agent: the side column of an agent's tab shows that agent's screenshots only, and its viewer stays within them.
struct ShotGalleryView: View {
  enum Size { case page, side }
  @Bindable var model: CrewModel
  var topic: Int
  var size: Size
  var agent: Int? = nil
  @State private var unfolded = false

  var body: some View {
    let list = ShotGallery.scoped(model.shots[topic] ?? [], agent: agent)
    if !list.isEmpty {
      switch size {
      case .page: pageSheet(list)
      case .side: sideSheet(list)
      }
    }
  }

  private func open(_ s: Shot) { model.openViewer(topic: topic, id: s.id, agent: agent) }

  // Three across on the page's measure, two rows, the rest folded in a line as the ended agents are.
  private func pageSheet(_ list: [Shot]) -> some View {
    let shown = unfolded ? list : Array(list.prefix(ShotGallery.page))
    return VStack(alignment: .leading, spacing: 8) {
      SectionLabel(title: tr("Captures"), count: list.count)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3), alignment: .leading, spacing: 16) {
        ForEach(shown) { s in
          ShotTile(model: model, shot: s, caption: true, agent: model.shotAgent(s)) { open(s) }
        }
      }
      if list.count > ShotGallery.page {
        FoldLine(open: unfolded, closed: tr("%d autres captures", list.count - ShotGallery.page), opened: tr("Masquer les captures plus anciennes")) {
          withAnimation(.easeOut(duration: 0.15)) { unfolded.toggle() }
        }
        .padding(.horizontal, -8).padding(.top, 2)
      }
    }
  }

  // All of them in a sideways slide, newest first, three in view at the column's width: the header's « Tout voir »
  // opens the viewer on the newest, a thumbnail on itself. Faded at an edge where the slide goes on.
  private func sideSheet(_ list: [Shot]) -> some View {
    SideSection(tr("Captures"), count: list.count, link: (tr("Tout voir"), { open(list[0]) })) {
      ShotSlide(model: model, topic: topic, list: list) { open($0) }.padding(.top, 2)
    }
  }
}

// A section's label on the ticket's page, its count beside it, as « Agents » and « Historique ».
struct SectionLabel: View {
  var title: String
  var count: Int? = nil
  var body: some View {
    HStack(spacing: 6) {
      Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
      if let count { Text(verbatim: "\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.faint) }
    }
  }
}

// The fold line of a list (« 3 agents terminés »): a chevron, what is folded; it opens in place.
struct FoldLine: View {
  var open: Bool
  var closed: String
  var opened: String
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.faint)
          .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 7)
        Text(open ? opened : closed).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
        Spacer()
      }
      .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
    }
    .buttonStyle(HoverRow())
  }
}

// A section header's link, on its right: its words and a chevron, muted, brighter on hover.
struct HeaderLink: View {
  var title: String
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 2) {
        Text(title).font(.system(size: 11.5, weight: .medium))
        Icon(.chevronRight, size: 11, line: 1.6)
      }
      .foregroundStyle(hover ? Ink.text : Ink.muted)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}

// The side column's slide: every screenshot at the size three take across the column, scrolled sideways (trackpad,
// wheel), a fade on the side where more are. CrewModel.slide brings one to its left edge.
struct ShotSlide: View {
  @Bindable var model: CrewModel
  var topic: Int
  var list: [Shot]
  var open: (Shot) -> Void
  @State private var edges = Edges()
  struct Edges: Equatable { var before = false; var after = false }

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView(.horizontal) {
      LazyHStack(spacing: 6) {
        ForEach(list) { s in
          ShotTile(model: model, shot: s, caption: false, agent: model.shotAgent(s), radius: 6) { open(s) }
            .containerRelativeFrame(.horizontal, count: ShotGallery.side, spacing: 6)
            .id(s.id)
        }
      }
      .scrollTargetLayout()
    }
    .scrollIndicators(.never)
    .onChange(of: model.slide[topic], initial: true) { _, id in
      if let id { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .leading) } }
    }
    .onScrollGeometryChange(for: Edges.self) { g in
      Edges(before: g.contentOffset.x > 1, after: g.contentOffset.x + g.containerSize.width < g.contentSize.width - 1)
    } action: { _, e in edges = e }
    .mask {
      HStack(spacing: 0) {
        LinearGradient(colors: [edges.before ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
        Color.black
        LinearGradient(colors: [.black, edges.after ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
      }
    }
    }
  }
}

// One screenshot as a tile: its thumbnail framed on a 16:10 tile (ShotGallery.fit: a page from its top-left, a phone
// or an element whole), a hairline around; on hover the hairline darkens and Espace shows on it, the one item it acts
// on. With a caption: the page's path, then the step that led to it.
struct ShotTile: View {
  static let aspect: CGFloat = 16 / 10
  @Bindable var model: CrewModel
  var shot: Shot
  var caption: Bool
  var agent: String
  var radius: CGFloat = 8
  var action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 7) {
        ShotThumb(path: shot.path, fullPage: shot.fullPage == true, radius: radius)
          .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(hover ? Ink.faint.opacity(0.55) : Ink.line))
          .overlay(alignment: .bottomTrailing) { if hover && caption { Kbd(tr("Espace")).padding(6).transition(.opacity) } }
        if caption {
          VStack(alignment: .leading, spacing: 2) {
            Text(shot.title).font(.mono(11.5)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            Text(shot.detail).font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(1)
          }
          .padding(.horizontal, 1)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { h in
      withAnimation(.easeOut(duration: 0.1)) { hover = h }
      if h { model.shotHover = shot.id } else if model.shotHover == shot.id { model.shotHover = nil }
    }
    .help("\(shot.title)\n\(shot.detail) · \(agent), \(Clock.ago(shot.date))" + (shot.prompt.map { "\n" + tr("Demandé : %@", $0) } ?? ""))
  }
}

// The thumbnail itself: decoded at the tile's size (ImageIO, cached), drawn from its top-left when it fills the tile.
struct ShotThumb: View {
  var path: String
  var fullPage: Bool
  var radius: CGFloat
  @State private var image: NSImage?
  @State private var gone = false
  @Environment(\.displayScale) private var scale

  var body: some View {
    Color.clear
      .aspectRatio(ShotTile.aspect, contentMode: .fit)
      .background(Ink.fill)
      .overlay {
        GeometryReader { g in
          let size = ShotImages.pixelSize(path)
          let fit = size.map { ShotGallery.fit(width: $0.width, height: $0.height, tile: ShotTile.aspect, fullPage: fullPage) } ?? .fillTop
          ZStack {
            Color.clear
            if let image {
              if fit == .fillTop {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                  .frame(width: g.size.width, height: g.size.height, alignment: .topLeading).clipped()
              } else {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                  .frame(width: g.size.width, height: g.size.height).padding(.vertical, 4)
              }
            } else if gone {
              Text(tr("Capture introuvable")).font(.system(size: 11)).foregroundStyle(Ink.faint).frame(width: g.size.width, height: g.size.height)
            }
          }
          .task(id: "\(path)@\(Int(g.size.width))") {
            guard g.size.width > 1, let size else { gone = size == nil; return }
            let max = ShotGallery.decodeSize(width: size.width, height: size.height, tileWidth: g.size.width, tile: ShotTile.aspect, fit: fit, scale: scale)
            if let i = ShotImages.cached(path, max: max) { image = i; return }
            image = await ShotImages.thumbnail(path, max: max)
            gone = image == nil
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
  }
}

// MARK: the viewer

// One screenshot over the content card, edge to edge (the bar and the rail stay), Quick Look's way: its caption on top (the page, the step, the
// agent and when), the image as large as the window allows (a full page scrolls from its top), the others in a strip
// under it, the actions at the bottom with their keys. ← → move, Esc or Espace close.
struct ShotViewer: View {
  @Bindable var model: CrewModel
  @State private var image: NSImage?

  var body: some View {
    if let s = model.viewed {
      let list = model.viewedList
      ZStack {
        VStack(spacing: 0) {
          header(s, list)
          stage(s)
          if list.count > 1 { strip(list, current: s.id) }
          footer(s)
        }
        .background(Ink.raised)
      }
      .task(id: s.path) { image = nil; image = await ShotImages.full(s.path) }
    }
  }

  private func header(_ s: Shot, _ list: [Shot]) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(s.title).font(.mono(12.5, .medium)).foregroundStyle(Ink.bright).lineLimit(1).truncationMode(.middle)
        HStack(spacing: 6) {
          if let a = model.agent(s.agentId) { Circle().fill(model.stateColor(a)).frame(width: 6, height: 6) }
          Text(model.shotAgent(s)).foregroundStyle(Ink.muted)
          Text("·").foregroundStyle(Ink.faint)
          Text(Clock.ago(s.date)).foregroundStyle(Ink.faint)
          if let host = s.host, host != "localhost" { Text("·").foregroundStyle(Ink.faint); Text(host).foregroundStyle(Ink.faint) }
        }
        .font(.system(size: 11.5)).lineLimit(1)
        if let prompt = s.prompt { PromptLine(prompt: prompt) { model.showInTranscript(s, at: s.promptSeq) }.padding(.top, 1) }
      }
      Spacer(minLength: 12)
      Text(ShotGallery.position(list, of: s.id)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.faint)
      HStack(spacing: 2) {
        arrow(.chevronLeft, enabled: list.first?.id != s.id, help: tr("Précédente") + "  ←") { model.stepViewer(-1) }
        arrow(.chevronRight, enabled: list.last?.id != s.id, help: tr("Suivante") + "  →") { model.stepViewer(1) }
      }
      Button { model.viewer = nil } label: {
        Icon(.x, size: 14, line: 1.5).foregroundStyle(Ink.muted).frame(width: 26, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(HoverRow()).help(tr("Fermer") + "  Esc")
    }
    .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 9).frame(minHeight: 54)
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
  }

  private func arrow(_ icon: Lucide, enabled: Bool, help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Icon(icon, size: 14, line: 1.5).foregroundStyle(enabled ? Ink.muted : Ink.faint.opacity(0.4)).frame(width: 26, height: 26).contentShape(Rectangle())
    }
    .buttonStyle(HoverRow()).disabled(!enabled).help(help)
  }

  // The image on the window's ground, fitted; a full page fills the width and scrolls from its top.
  private func stage(_ s: Shot) -> some View {
    GeometryReader { g in
      let room = CGSize(width: g.size.width - 48, height: g.size.height - 40)
      Group {
        if let image {
          let w = image.size.width, h = image.size.height
          if s.fullPage == true && h / w > room.height / max(room.width, 1) {
            ScrollView(.vertical) {
              let width = min(room.width, w)
              Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: width)
                .overlay(Rectangle().strokeBorder(Ink.line))
                .padding(.vertical, 20).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
          } else {
            let k = min(room.width / w, room.height / h, 1) // never past one point per pixel
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
              .frame(width: w * k, height: h * k)
              .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
              .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Ink.line))
              .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
              .frame(width: g.size.width, height: g.size.height)
          }
        } else {
          ProgressView().controlSize(.small).frame(width: g.size.width, height: g.size.height)
        }
      }
    }
    .background(Ink.side)
  }

  // The others, small, the one shown outlined in the accent (the selection's state): a click goes to it.
  private func strip(_ list: [Shot], current: String) -> some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(list) { s in
            Button { model.viewer?.id = s.id } label: {
              ShotThumb(path: s.path, fullPage: s.fullPage == true, radius: 4).frame(width: 64)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                  .strokeBorder(s.id == current ? Ink.blue : Ink.line, lineWidth: s.id == current ? 2 : 1))
                .opacity(s.id == current ? 1 : 0.75)
            }
            .buttonStyle(.plain).id(s.id)
          }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
      }
      .scrollIndicators(.never)
      .frame(maxWidth: .infinity)
      .background(Ink.side)
      .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
      .onChange(of: current, initial: true) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(current, anchor: .center) } }
    }
  }

  private func footer(_ s: Shot) -> some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(s.detail).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineLimit(1)
        if let v = s.verify { Text(tr("Vérification « %@ »", v)).font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(1) }
      }
      Spacer(minLength: 12)
      ActionButton(title: tr("Montrer dans le Finder"), key: "⌥⌘R", primary: false) { model.reveal(s.path) }
      ActionButton(title: tr("Copier"), key: "⌘C", primary: false) { model.copyShot(s) }
      ActionButton(title: tr("Voir dans l’échange"), key: "↵", primary: true) { model.showInTranscript(s) }
    }
    .padding(.horizontal, 18).frame(height: 56)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
  }

}

// The viewer's « Demandé : … »: the message that started the screenshot's turn, in a quiet line under its agent; a
// click opens the agent's tab at that message, as « Voir dans l'échange » does at the screenshot.
struct PromptLine: View {
  var prompt: String
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Text(tr("Demandé :")).foregroundStyle(Ink.faint)
        Text(prompt).foregroundStyle(hover ? Ink.text : Ink.muted).lineLimit(1).truncationMode(.tail)
        Icon(.chevronRight, size: 10, line: 1.6).foregroundStyle(Ink.faint).opacity(hover ? 1 : 0)
      }
      .font(.system(size: 11.5))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(tr("Voir ce message dans l’échange"))
  }
}
