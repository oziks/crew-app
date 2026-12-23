import AppKit
import InboxCore
import InboxUI
import SwiftUI

// Inbox IDE 2 (canvas "Inbox IDE façon Claap", direction D): Claap's frame. The window's tabs sit in its title bar
// (after the Crew pill, the assistant's way in: one tab per space opened from the rail, the tickets and pilots opened
// from them); a rail of spaces on the window's ground; one inset card for the tab in front: a space's table, a ticket
// or a pilot, under a breadcrumb.

enum Bar2 {
  static let minTab: CGFloat = 110 // the narrowest a long title is squeezed to when the bar is full, the rest behind the chevron
  static let maxTab: CGFloat = 232 // the widest a tab gets: below it, a tab is as wide as its title
  static let height: CGFloat = 40 // the title bar: tabs and traffic lights on one line
  static let tab: CGFloat = 32 // a tab, standing on the card's top edge
  static let lights: CGFloat = 22 // the traffic lights' centre, and the tabs' labels', from the window's top
}

struct IDE2View: View {
  @Bindable var model: IDEModel
  var body: some View {
    VStack(spacing: 0) {
      WindowBar(model: model).zIndex(1) // above the card: the active tab covers its top edge and opens into it
      HStack(spacing: 0) {
        Rail(model: model)
        VStack(spacing: 0) {
          Group {
            switch model.page {
            case .ticket: TicketPage(model: model)
            case .pilot(let id) where model.agent(id)?.kind == "assistant": AssistantPage(model: model, agentId: id)
            case .pilot(let id): PilotPage(model: model, pilotId: id)
            case .space: SpacePage(model: model)
            case .settings: SettingsPage(model: model)
            case .network: NetworkPage(model: model)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .transaction(value: model.page) { $0.animation = nil; $0.disablesAnimations = true }
          KeyBar(model: model)
        }
        .background(Ink.bg)
        .overlay { if model.viewer != nil { ShotViewer(model: model) } } // over the content, its edges the card's
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.tabLine))
        .padding(.trailing, 8).padding(.bottom, 8)
      }
    }
    .background(Ink.well.ignoresSafeArea())
    .background(TrafficLights(centerY: Bar2.lights))
    .foregroundStyle(Ink.text)
    .overlay { if model.paletteOpen { CommandPalette(model: model) } }
    .overlay { if model.pilotDraft != nil { PilotSheet(model: model) } }
    .overlay { if model.ticketDraft != nil { NewTicketSheet(model: model) } }
    .overlay { if model.launchDraft != nil { LaunchSheet(model: model) } }
    .overlay { if model.remindDraft != nil { RemindSheet(model: model) } }
    .ignoresSafeArea()
  }
}

// MARK: title bar

// The traffic lights lowered onto the tabs' line, as Claap does; put back after every resize and full screen.
struct TrafficLights: NSViewRepresentable {
  var centerY: CGFloat
  final class Placer: NSView {
    var centerY: CGFloat = 22
    private var observers: [NSObjectProtocol] = []
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observers.forEach(NotificationCenter.default.removeObserver)
      guard let w = window else { return }
      let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                                        NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification]
      observers = names.map { NotificationCenter.default.addObserver(forName: $0, object: w, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      } }
      DispatchQueue.main.async { self.place() }
    }
    // AppKit lays the title bar out again when the look changes: the buttons go back up unless placed again.
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      DispatchQueue.main.async { self.place() }
    }
    func place() {
      guard let w = window, !w.styleMask.contains(.fullScreen),
            let close = w.standardWindowButton(.closeButton), let bar = close.superview, let container = bar.superview else { return }
      // The title bar grows to the tabs' line, and the buttons sit on its centre.
      let height = centerY * 2
      if container.frame.height != height {
        container.frame = NSRect(x: container.frame.minX, y: w.frame.height - height, width: container.frame.width, height: height)
      }
      for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
        guard let b = w.standardWindowButton(kind) else { continue }
        b.setFrameOrigin(NSPoint(x: 18 + CGFloat(i) * 20, y: bar.frame.height - centerY - b.frame.height / 2))
      }
    }
  }
  func makeNSView(context: Context) -> Placer { let v = Placer(); v.centerY = centerY; return v }
  func updateNSView(_ v: Placer, context: Context) { v.centerY = centerY; DispatchQueue.main.async { v.place() } }
}

struct WindowBar: View {
  @Bindable var model: IDEModel
  @State private var hovered: Page?
  @State private var drag = TabDrag() // the tab being dragged, and how far it is from its slot
  var body: some View {
    let pages = model.tabPages
    HStack(alignment: .bottom, spacing: 0) {
      Color.clear.frame(width: 84, height: 1) // the traffic lights
      LinkBadge(link: Links.github, mark: BrandMark.github) { model.flash($0) }.padding(.trailing, 6)
      LinkBadge(link: Links.notion, mark: BrandMark.notion) { model.flash($0) }.padding(.trailing, 10)
      GeometryReader { g in
        // Each tab as wide as its title, up to a maximum; no minimum, a short one stays short. When they no longer
        // fit, the longest titles shrink first, then the tabs that still do not fit go behind a chevron, as in
        // Claap: the one in front always stays in the bar.
        let room = g.size.width - 16
        let own = Dictionary(uniqueKeysWithValues: pages.map { ($0, natural($0)) })
        let shown = fitted(pages, natural: own, room: room)
        let hidden = pages.filter { !shown.contains($0) }
        let widths = TabWidths.squeeze(shown.map { own[$0] ?? Bar2.maxTab }, into: room - (hidden.isEmpty ? 0 : 56))
        let width = Dictionary(uniqueKeysWithValues: zip(shown, widths))
        HStack(alignment: .bottom, spacing: 0) {
          ForEach(shown, id: \.self) { p in
            tab(p, width: width[p], pages: shown)
              // AppKit owns the press and the drag: a click selects, a drag reorders, the window stays put.
              .overlay(TabGrip(model: model, drag: drag, page: p, widths: width, group: shown, closes: true))
              .opacity(drag.page == p ? 0 : 1) // its slot stays, the tab itself is drawn above, under the pointer
          }
          if !hidden.isEmpty { HiddenTabs(model: model, hidden: hidden) }
          Spacer(minLength: 0)
        }
        .frame(height: Bar2.height, alignment: .bottom)
        // The dragged tab is drawn apart from the row, at the pointer, in the window's coordinates: the row's slots
        // slide with a spring when two tabs swap, and a tab inside the row would slide back with its slot for an
        // instant before the pointer caught it up again.
        .overlay(alignment: .bottomLeading) {
          if let p = drag.page, shown.contains(p) {
            tab(p, width: width[p], pages: shown)
              .offset(x: drag.x - g.frame(in: .global).minX)
              .allowsHitTesting(false)
              .transaction { if drag.held { $0.animation = nil } }
          }
        }
      }
      .frame(height: Bar2.height)
      HStack(spacing: 14) {
        if let toast = model.toast {
          HStack(spacing: 8) {
            if model.toastFailed { Circle().fill(Ink.red).frame(width: 6, height: 6) }
            Text(toast).foregroundStyle(model.toastFailed ? Ink.red : Ink.muted).lineLimit(1)
            if let a = model.toastAction {
              Button(a.label) { model.runToastAction() }.buttonStyle(.plain).foregroundStyle(Ink.blueLight)
            }
            if model.toastFailed {
              Button { model.dismissToast() } label: { Icon(.x, size: 12, line: 1.5) }.buttonStyle(.plain).foregroundStyle(Ink.faint)
                .help(tr("Fermer"))
            }
          }
          .font(.system(size: 12))
          .transition(.opacity)
        }
        if !model.connected {
          HStack(spacing: 6) { Circle().fill(Ink.red).frame(width: 6, height: 6); Text(tr("Moteur hors ligne")).foregroundStyle(Ink.red) }
        }
        Button { model.openNewTicket() } label: {
          HStack(spacing: 7) { Text(tr("Nouveau ticket")).fontWeight(.semibold); Text("⌘N").opacity(0.72) }
            .font(.system(size: 12)).foregroundStyle(Ink.onAccent)
            .padding(.horizontal, 11).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.blue))
        }
        .buttonStyle(.plain)
      }
      .font(.system(size: 12))
      .fixedSize()
      .frame(height: Bar2.lights * 2)
      .padding(.leading, 12).padding(.trailing, 10)
      .frame(height: Bar2.height, alignment: .top)
    }
    .frame(height: Bar2.height)
    .background {
      // The bar's empty space moves the window and zooms it, as a title bar does.
      Color.clear.contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .onTapGesture(count: 2) { TopBar.titleBarDoubleClick() }
    }
    .animation(.easeOut(duration: 0.15), value: model.toast)
    .animation(.spring(response: 0.25, dampingFraction: 0.9), value: model.pages)
  }

  // A tab's own width: its icon, its title in the selected weight (so selecting it never changes its width), its
  // dot or ×, up to the maximum.
  func natural(_ p: Page) -> CGFloat {
    func w(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
    let title = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    var text = w(model.pageTitle(p), title)
    if case .ticket(let id) = p {
      text = w("#\(id) ", .monospacedSystemFont(ofSize: 11, weight: .regular))
        + w(model.topics.first { $0.id == id }?.bareTitle ?? "", title)
    }
    // leading 12, icon 15, then three 7-point gaps (icon, title, spacer, dot/×), the 16-point ×, trailing 7, and a few
    // points so a title never truncates by a rounding
    return min(Bar2.maxTab, 12 + 15 + 7 + text + 7 + 7 + 16 + 7 + 4)
  }

  // The tabs on show: all of them while they fit at their narrowest, else the first ones and the one in front.
  func fitted(_ pages: [Page], natural: [Page: CGFloat], room: CGFloat) -> [Page] {
    func least(_ ps: [Page]) -> CGFloat { ps.map { min(natural[$0] ?? Bar2.maxTab, Bar2.minTab) }.reduce(0, +) }
    if least(pages) <= room { return pages }
    var n = pages.count
    while n > 1, least(Page.fitting(pages, front: model.page, slots: n).shown) > room - 56 { n -= 1 }
    return Page.fitting(pages, front: model.page, slots: n).shown
  }

  func tab(_ p: Page, width: CGFloat?, pages: [Page]) -> some View {
    let i = pages.firstIndex(of: p) ?? 0
    let next = pages.indices.contains(i + 1) ? pages[i + 1] : nil
    let active = model.page == p
    // A hairline between two bare tabs only.
    let separated: Bool = {
      guard !active, let n = next, n != model.page else { return false }
      return hovered != p && hovered != n
    }()
    return WindowTab(model: model, page: p, active: active, hovered: hovered == p, separated: separated, width: width)
      .onHover { on in if on { hovered = p } else if hovered == p { hovered = nil } }
      .zIndex(active ? 1 : 0)
      .transition(.opacity)
  }
}

// A tab's drag, as Chrome does it: the tab follows the pointer, and its slot is where its middle is, so it takes a
// neighbour's place past half of it. The slot comes from the pointer's distance to where the press was, in the
// window's coordinates, which nothing in the bar moves: the same pointer always gives the same order.
@Observable final class TabDrag {
  var page: Page? // the tab being dragged
  var x: CGFloat = 0 // its left edge, in the window, where it is drawn
  var held = false // under the pointer: drawn with no animation
  @ObservationIgnored var slotStart: CGFloat = 0 // the left edge of the first tab, in the window
  @ObservationIgnored var start: CGFloat = 0 // the press, in the window
  @ObservationIgnored var origin: CGFloat = 0 // its left edge at the press, from the first tab's
  @ObservationIgnored var own: CGFloat = 0 // its width
  @ObservationIgnored var others: [CGFloat] = [] // the other tabs' widths, in their order at the press
  @ObservationIgnored var moving = false // past the few points that still make a click

  // Where the tab is drawn for a drag of `dx`, from the first tab's left edge: its place at the press plus the
  // drag, kept within the row.
  func left(dx: CGFloat) -> CGFloat { min(max(origin + dx, 0), max(others.reduce(0, +), 0)) }
  // Its place among the others: the gap between them whose left edge is nearest to where it is drawn. The tabs
  // keep their own widths, and the order only follows the pointer: the same pointer always gives the same order.
  func index(dx: CGFloat) -> Int { TabWidths.index(left: left(dx: dx), among: others) }
}

// The tabs' widths, pure: kept apart so the checks can run them.
enum TabWidths {
  // Squeezes widths into `room`: the widest shrink first, down to the narrowest allowed; a narrow tab keeps its width.
  static func squeeze(_ w: [CGFloat], into room: CGFloat, floor: CGFloat = Bar2.minTab) -> [CGFloat] {
    guard w.reduce(0, +) > room, !w.isEmpty else { return w }
    var lo = floor, hi = w.max() ?? floor // the cap: every tab wider than it is cut to it
    for _ in 0..<30 { let c = (lo + hi) / 2; if w.map({ min($0, c) }).reduce(0, +) > room { hi = c } else { lo = c } }
    return w.map { min($0, lo) }
  }
  // The gap, among tabs of these widths, whose left edge is nearest to `left`.
  static func index(left: CGFloat, among others: [CGFloat]) -> Int {
    var best = 0, edge: CGFloat = 0, bestDistance = abs(left)
    for (i, w) in others.enumerated() {
      edge += w
      if abs(left - edge) < bestDistance { best = i + 1; bestDistance = abs(left - edge) }
    }
    return best
  }
  // Where gap `i` starts.
  static func edge(_ i: Int, among others: [CGFloat]) -> CGFloat { others.prefix(i).reduce(0, +) }
}

// Over a tab: takes the press away from the title bar (which would move the window) and from SwiftUI's gestures.
// Only the left button's press stops here; the × , the right click's menu and the middle click go through.
struct TabGrip: NSViewRepresentable {
  var model: IDEModel
  var drag: TabDrag
  var page: Page
  var widths: [Page: CGFloat]
  var group: [Page] // the tabs on show, in order: the ones it moves among
  var closes: Bool // a × at its end, left to its button

  final class View: NSView {
    var grip: TabGrip?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // as in Safari and Chrome, a tab answers the first click
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard NSApp.currentEvent?.type == .leftMouseDown, let grip, let hit = super.hitTest(point) else { return nil }
      if grip.closes, convert(point, from: superview).x > bounds.maxX - 28 { return nil } // the ×
      return hit
    }
    // While the pointer is over a tab the window is not movable: the title bar's own drag never starts there.
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { window?.isMovable = false }
    override func mouseExited(with event: NSEvent) { if grip?.drag.page == nil { window?.isMovable = true } }
    override func viewWillMove(toWindow newWindow: NSWindow?) { if newWindow == nil, grip?.drag.page == nil { window?.isMovable = true } }

    override func mouseDown(with e: NSEvent) {
      guard let grip else { return }
      let d = grip.drag
      d.start = e.locationInWindow.x
      let at = grip.group.firstIndex(of: grip.page) ?? 0
      let w = grip.group.map { grip.widths[$0] ?? Bar2.maxTab }
      d.origin = w.prefix(at).reduce(0, +)
      d.own = w[at]
      d.others = w.enumerated().filter { $0.offset != at }.map(\.element)
      d.slotStart = convert(bounds, to: nil).minX - d.origin
      d.moving = false
      grip.model.go(grip.page) // Chrome selects a tab on the press
    }
    override func mouseDragged(with e: NSEvent) {
      guard let grip else { return }
      let d = grip.drag, dx = e.locationInWindow.x - d.start
      if !d.moving {
        guard abs(dx) >= 4 else { return }
        d.moving = true; d.held = true
        d.x = d.slotStart + d.left(dx: dx); d.page = grip.page
      }
      let model = grip.model, group = model.pages.filter { grip.group.contains($0) }
      let to = d.index(dx: dx)
      if let at = group.firstIndex(of: grip.page), group.indices.contains(to), to != at {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) { model.movePage(grip.page, to: group[to]) }
      }
      d.x = d.slotStart + d.left(dx: dx)
    }
    override func mouseUp(with e: NSEvent) {
      guard let d = grip?.drag else { return }
      if d.moving, let grip {
        // Let go: it settles in its slot, then the row's own tab shows again.
        let group = grip.model.pages.filter { grip.group.contains($0) }
        let slot = d.slotStart + TabWidths.edge(group.firstIndex(of: grip.page) ?? 0, among: d.others)
        let page = d.page
        d.held = false
        withAnimation(.spring(response: 0.18, dampingFraction: 0.95)) { d.x = slot } completion: {
          if d.page == page, !d.held { d.page = nil }
        }
      } else { d.page = nil }
      d.moving = false
      if let w = window, !NSMouseInRect(w.mouseLocationOutsideOfEventStream, convert(bounds, to: nil), false) { w.isMovable = true }
    }
  }
  func makeNSView(context: Context) -> View { let v = View(); v.grip = self; return v }
  func updateNSView(_ v: View, context: Context) { v.grip = self }
}

// The tabs that no longer fit, behind "⌄ 4": pick one to bring it to the front, or tidy them all.
struct HiddenTabs: View {
  @Bindable var model: IDEModel
  var hidden: [Page]
  @State private var hover = false
  var body: some View {
    Menu {
      Section(tr("Onglets cachés")) {
        ForEach(hidden, id: \.self) { p in
          Button(model.pageTitle(p)) { model.go(p) }
        }
      }
      Divider()
      if model.tabPages.contains(model.page) { Button(tr("Fermer les autres onglets")) { model.closeOtherPages(model.page) } }
      Button(tr("Fermer tous les onglets")) { model.closeAllPages() }
    } label: {
      HStack(spacing: 4) {
        Icon(.chevronDown, size: 13, line: 1.6)
        Text(verbatim: "\(hidden.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
      }
      .foregroundStyle(hover ? Ink.bright : Ink.muted)
      .padding(.horizontal, 8).frame(height: 24)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fillStrong : Ink.fill))
      .contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .onHover { hover = $0 }
    .padding(.leading, 6)
    .padding(.bottom, Bar2.height - Bar2.lights - 12) // its centre on the tabs' line
    .help(tr("%d onglets cachés", hidden.count))
  }
}

struct WindowTab: View {
  @Bindable var model: IDEModel
  var page: Page
  var active: Bool
  var hovered: Bool
  var separated: Bool
  var width: CGFloat?
  @State private var closeHover = false

  var body: some View {
    HStack(spacing: 7) {
      icon
      label.lineLimit(1).truncationMode(.tail).layoutPriority(1) // the title takes the room before the spacer
      Spacer(minLength: 0)
      ZStack {
        if let c = dot { LiveDot(color: c, live: working).frame(width: 7).opacity(hovered || active ? 0 : 1) }
        closeButton(page).opacity(hovered || active ? 1 : 0)
      }
    }
    .padding(.leading, 12).padding(.trailing, 7)
    // Icon, title and × centred on the traffic lights' line, which is also the hover pill's centre: as in Chrome,
    // the pill wraps the label evenly and the selected tab keeps the label where the pill had it.
    .padding(.bottom, 2 * (Bar2.height - Bar2.tab / 2 - Bar2.lights))
    .frame(width: width, height: Bar2.tab)
    .background(alignment: .top) {
      if active {
        // Chrome's shape, one point lower than the bar: it covers the card's top edge and its flares meet it.
        ZStack {
          TabShape(radius: 10, flare: 8).fill(Ink.bg)
          TabShape(radius: 10, flare: 8, lift: 0.5).stroke(Ink.tabLine, lineWidth: 1)
        }
        .frame(height: Bar2.tab + 1).padding(.horizontal, -8)
      } else if hovered {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.fill)
          .frame(height: 26).padding(.top, Bar2.lights - (Bar2.height - Bar2.tab) - 13).padding(.horizontal, 3) // centred on the label
      }
    }
    .overlay(alignment: .trailing) {
      if separated { RoundedRectangle(cornerRadius: 0.5).fill(Ink.tabLine).frame(width: 1, height: 14).offset(x: 0.5, y: -2) }
    }
    .contentShape(Rectangle())
    .onTapGesture { model.go(page) }
    .onMiddleClick { model.closePage(page) }
    .contextMenu {
      Button(tr("Fermer l’onglet")) { model.closePage(page) }
      Button(tr("Fermer les autres onglets")) { model.closeOtherPages(page) }
    }
    .help(help)
    .animation(.easeOut(duration: 0.12), value: hovered)
  }

  @ViewBuilder var icon: some View {
    switch page {
    case .space(let s):
      Icon(s.lucide, size: 15, line: 1.35).foregroundStyle(active ? Ink.bright : Ink.muted)
    case .ticket:
      Icon(.fileText, size: 14, line: 1.3).foregroundStyle(active ? Ink.muted : Ink.faint)
    case .pilot(let id) where model.agent(id)?.kind == "assistant":
      CrewAvatar(size: 15)
    case .pilot(let id):
      Icon(model.agent(id)?.kind == "tickets" ? .pencilLine : .network, size: 14, line: 1.3).foregroundStyle(Ink.blueLight)
    case .settings:
      Icon(.settings, size: 15, line: 1.35).foregroundStyle(active ? Ink.bright : Ink.muted)
    case .network:
      Icon(.orbit, size: 15, line: 1.35).foregroundStyle(active ? Ink.bright : Ink.muted)
    }
  }

  @ViewBuilder var label: some View {
    let weight: Font.Weight = active ? .semibold : .medium
    let color = active ? Ink.bright : Ink.muted
    switch page {
    case .space, .settings, .network:
      Text(model.pageTitle(page)).font(.system(size: 12.5, weight: weight)).foregroundStyle(color)
    case .ticket(let id):
      Text(verbatim: "#\(id) ").font(.mono(11)).foregroundColor(Ink.faint)
        + Text(model.topics.first { $0.id == id }?.bareTitle ?? "").font(.system(size: 12.5, weight: weight)).foregroundColor(color)
    case .pilot(let id) where model.agent(id)?.kind == "assistant":
      Text("Crew").font(.system(size: 12.5, weight: weight)).foregroundStyle(color)
    case .pilot(let id):
      Text(model.agent(id).map { model.title($0) } ?? "").font(.system(size: 12.5, weight: weight)).foregroundStyle(color)
    }
  }

  func closeButton(_ page: Page) -> some View {
    Button { model.closePage(page) } label: {
      Icon(.x, size: 12, line: 1.5).foregroundStyle(closeHover ? Ink.bright : Ink.faint)
        .frame(width: 16, height: 16)
        .background(Circle().fill(closeHover ? Ink.fillStrong : .clear))
    }
    .buttonStyle(.plain)
    .onHover { closeHover = $0 }
    .help(tr("Fermer l’onglet") + "  ⌘W")
  }

  // Its state, said by a dot until the pointer brings the ×.
  var dot: Color? {
    switch page {
    case .ticket(let id): return model.stateColor(id)
    case .pilot(let id):
      guard let a = model.agent(id), a.status != "ended" else { return nil }
      return a.pilot?.paused == true ? Ink.faint : model.stateColor(a)
    case .space, .settings, .network: return nil
    }
  }
  var working: Bool {
    switch page {
    case .ticket(let id): return model.agents(of: id).contains { $0.status == "working" }
    case .pilot(let id): return model.agent(id)?.status == "working"
    case .space, .settings, .network: return false
    }
  }
  var help: String {
    switch page {
    case .space: return model.pageTitle(page) + "  ⌃⇥ " + tr("passe d’un onglet à l’autre")
    case .ticket(let id): return "#\(id) " + (model.topics.first { $0.id == id }?.bareTitle ?? "")
    case .pilot(let id): return model.agent(id).map { model.title($0) } ?? ""
    case .settings: return tr("Réglages") + "  ⌘,"
    case .network: return "Network"
    }
  }
}

// The assistant's way in: Crew's face at the top of the rail, lit while its conversation is in front. Not a tab
// (never dragged, closed or hidden).
struct RailCrew: View {
  @Bindable var model: IDEModel
  nonisolated(unsafe) static var frame: CGRect = .zero // in the window: the selftest clicks it
  @State private var hover = false
  var body: some View {
    let active = model.onAssistant
    Button { model.openAssistant() } label: {
      CrewAvatar(size: 24).opacity(active || hover ? 1 : 0.85)
        .frame(width: 36, height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(active ? Ink.fillStrong : hover ? Ink.fill : .clear))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(active ? Ink.line : .clear))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { RailCrew.frame = $0 }
    .demoAnchor("crew")
    .help(tr("Crew, ton assistant") + "  ⌘J")
    .accessibilityLabel("Crew")
  }
}

// MARK: rail

struct Rail: View {
  @Bindable var model: IDEModel
  nonisolated(unsafe) static var searchFrame: CGRect = .zero // the magnifier, in the window: the selftest clicks it
  var body: some View {
    VStack(spacing: 4) {
      // Crew, the assistant (⌘J): first in the rail, the place the user starts from; it takes no tab.
      RailCrew(model: model)
      hairline
      // The global search (⌘K), above the spaces: lit while the palette is open.
      RailButton(icon: .search, title: tr("Rechercher"), key: "", shortcut: "⌘K", count: 0, urgent: false,
                 active: model.paletteOpen) { if !model.paletteOpen { model.togglePalette() } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Rail.searchFrame = $0 }
      hairline
      // Counts only where they ask for something: what waits for the user, and the unread tickets.
      RailButton(icon: Scope.waiting.lucide, title: Scope.waiting.title, key: "A", count: model.count(.waiting), urgent: true,
                 active: model.railSpace == .waiting) { model.setScope(.waiting) }
      RailButton(icon: Scope.later.lucide, title: Scope.later.title, key: "L", count: 0, urgent: false,
                 active: model.railSpace == .later) { model.setScope(.later) }
      hairline
      RailButton(icon: .inbox, title: "Tickets", key: "T", count: model.count(.new), urgent: false,
                 active: model.railSpace?.isTickets == true) { model.setScope(model.ticketsView) }
      RailButton(icon: Scope.prs.lucide, title: Scope.prs.title, key: "R", count: 0, urgent: false,
                 active: model.railSpace == .prs) { model.setScope(.prs) }
      hairline
      RailButton(icon: Scope.pilots.lucide, title: Scope.pilots.title, key: "P", count: 0, urgent: false,
                 active: model.railSpace == .pilots) { model.setScope(.pilots) }
      hairline
      RailButton(icon: .orbit, title: "Network", key: "", shortcut: "", count: 0, urgent: false,
                 active: model.onNetwork) { model.openNetwork() }
      Spacer()
      // Pinned at the rail's foot, as an app's settings are: lit while their tab is in front.
      RailButton(icon: .settings, title: tr("Réglages"), key: "", shortcut: "⌘,", count: 0, urgent: false,
                 active: model.onSettings) { model.openSettings() }
    }
    .padding(.top, 2).padding(.bottom, 10)
    .frame(width: 60)
  }
  var hairline: some View { Rectangle().fill(Ink.tabLine).frame(width: 20, height: 1).padding(.vertical, 6) }
}

struct RailButton: View {
  var icon: Lucide
  var title: String
  var key: String
  var shortcut: String? = nil // its own shortcut, instead of G and its key
  var count: Int
  var urgent: Bool
  var active: Bool
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      Icon(icon, size: 19, line: 1.45)
        .foregroundStyle(active ? Ink.bright : hover ? Ink.text : Ink.faint)
        .frame(width: 36, height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(active ? Ink.fillStrong : hover ? Ink.fill : .clear))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(active ? Ink.line : .clear))
        .overlay(alignment: .topTrailing) {
          if count > 0 {
            Text(verbatim: "\(count)").font(.system(size: 9.5, weight: .semibold).monospacedDigit())
              .foregroundStyle(urgent ? Ink.onAccent : Ink.muted)
              .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
              .background(Capsule().fill(urgent ? Ink.blue : Ink.raised))
              .overlay(Capsule().strokeBorder(urgent ? .clear : Ink.line))
              .offset(x: 4, y: -3)
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help("\(title)  " + (shortcut ?? "G \(key)"))
    .accessibilityLabel(title)
  }
}

// MARK: a space's page

struct SpacePage: View {
  @Bindable var model: IDEModel
  var body: some View {
    VStack(spacing: 0) {
      SpaceHeader(model: model).zIndex(2)
      if model.scope.isTickets { ViewChips(model: model) }
      HStack(spacing: 0) {
        if model.scope == .pilots { PilotTable(model: model) }
        else if model.scope == .waiting {
          // The board (direction B): À moi in front, pilots and tickets alike; the other columns in the rail.
          if model.scopeSections.isEmpty, model.query.isEmpty { CalmPane(model: model) } else { TicketTable(model: model) }
          if !model.peek {
            BallRail(model: model).frame(width: 300)
              .overlay(alignment: .leading) { Rectangle().fill(Ink.line).frame(width: 1) }
          }
        }
        else { TicketTable(model: model) }
        if model.peek, let t = model.topic {
          PeekPanel(model: model, topic: t).frame(width: 400)
            .overlay(alignment: .leading) { Rectangle().fill(Ink.line).frame(width: 1) }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .animation(.easeOut(duration: 0.18), value: model.peek)
    }
  }
}

// The board's other columns beside À moi (direction B): each only shows, none asks; a card comes back to À moi on
// its date or its signal (a follow-up date, the production, an agent's turn).
struct BallRail: View {
  @Bindable var model: IDEModel
  @Environment(\.drawnStill) private var still
  var body: some View {
    if still { lanes.frame(maxHeight: .infinity, alignment: .top).background(Ink.side) }
    else { ScrollView { lanes }.scrollIndicators(.never).background(Ink.side) }
  }

  var lanes: some View {
      VStack(alignment: .leading, spacing: 18) {
        ForEach([Ball.waiting, .agent, .ship, .later], id: \.self) { ball in
          let items = model.board(ball)
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(ball.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
              Text(verbatim: "\(items.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            if items.isEmpty {
              Text(tr("Rien")).font(.system(size: 12)).foregroundStyle(Ink.faint).padding(.horizontal, 10)
            }
            ForEach(items) { item in BallRailRow(model: model, item: item, color: Self.color(ball)) }
          }
        }
      }
      .padding(.horizontal, 8).padding(.vertical, 14)
  }

  // A state colour per column, the rows' dot: the accent stays for À moi.
  static func color(_ b: Ball) -> Color {
    switch b {
    case .me: return Ink.blue
    case .waiting: return Ink.amberDot
    case .agent: return Ink.cyan
    case .ship: return Ink.green
    case .later: return Ink.faint.opacity(0.5)
    }
  }
}

struct BallRailRow: View {
  @Bindable var model: IDEModel
  var item: IDEModel.Item
  var color: Color
  @State private var hover = false
  var body: some View {
    let t = item.topic
    let cursor = t.id == model.selectedTopic
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 7) {
        LiveDot(color: color, live: item.working).frame(width: 7)
        Text(t.bareTitle).font(.system(size: 12.5, weight: .medium)).foregroundStyle(cursor ? Ink.bright : Ink.text).lineLimit(1)
        Spacer(minLength: 4)
        Text(Clock.age(t.minutes)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.faint).lineLimit(1).fixedSize()
      }
      if !item.line.isEmpty {
        Text(item.line).font(.system(size: 11.5)).foregroundStyle(Ink.muted).lineLimit(1).padding(.leading, 14)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(cursor ? Ink.fillStrong : hover ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { model.select(t); model.openTicket(t.id, toRequest: false) }
    .help("#\(t.id) · " + item.line)
  }
}

struct SpaceHeader: View {
  @Bindable var model: IDEModel
  @FocusState private var focused: Bool
  var body: some View {
    let s = model.scope
    HStack(spacing: 10) {
      Icon(s.lucide, size: 18, line: 1.45).foregroundStyle(Ink.muted)
      Text(s.isTickets ? "Tickets" : s.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.bright)
      if !s.isTickets { Text(verbatim: "\(model.count(s))").font(.system(size: 13).monospacedDigit()).foregroundStyle(Ink.faint) }
      Spacer(minLength: 12)
      if s.isTickets, !model.query.trimmingCharacters(in: .whitespaces).isEmpty, !model.queueable.isEmpty {
        GhostButton(title: tr("Dépiler ces %d tickets", model.queueable.count), key: "⌘⇧D") { model.openPilotSheet() }
      }
      if s != .pilots {
        HStack(spacing: 7) {
          Icon(.search, size: 14, line: 1.35).foregroundStyle(Ink.faint)
          TextField("", text: $model.query, prompt: Text(tr("Filtrer")).foregroundColor(Ink.faint))
            .textFieldStyle(.plain).font(.system(size: 12.5))
            .focused($focused)
            .onChange(of: focused) { model.searchFocused = focused }
            .onChange(of: model.focusSearch) { focused = true }
            .onChange(of: model.blurSearch) { focused = false }
            .onChange(of: model.query) { model.queryChanged() }
          if !focused, model.query.isEmpty { Kbd("/") }
        }
        .padding(.horizontal, 10).frame(width: 240, height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.fill))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(focused ? Ink.selStroke : .clear))
        .overlay(alignment: .topTrailing) {
          if model.suggesting { SuggestionList(model: model).frame(width: 360).offset(y: 34) }
        }
      }
    }
    .padding(.leading, 20).padding(.trailing, 14)
    .frame(height: 52)
  }
}

// Tickets' views, as Claap's "All Meetings · My Meetings · My Video Clips": one page, three cuts.
struct ViewChips: View {
  @Bindable var model: IDEModel
  var body: some View {
    HStack(spacing: 4) {
      ForEach([Scope.new, .doing, .todo]) { s in
        Chip(title: s.title, count: model.count(s), key: String(s.key).uppercased(), active: model.scope == s) { model.setScope(s) }
      }
      Spacer()
    }
    .padding(.horizontal, 14).padding(.bottom, 12)
  }
  struct Chip: View {
    var title: String
    var count: Int
    var key: String
    var active: Bool
    var action: () -> Void
    @State private var hover = false
    var body: some View {
      Button(action: action) {
        HStack(spacing: 7) {
          Text(title).font(.system(size: 12.5, weight: active ? .semibold : .medium)).foregroundStyle(active ? Ink.bright : hover ? Ink.text : Ink.muted)
          Text(verbatim: "\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.faint)
        }
        .padding(.horizontal, 12).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(active ? Ink.fillStrong : hover ? Ink.fill : .clear))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(active ? Ink.line : .clear))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hover = $0 }
      .help("\(title)  G \(key)")
    }
  }
}

// The table's columns: the ticket takes what is left.
struct Columns {
  var agent: CGFloat
  var last: CGFloat // « Dernière action » in place of Màj (the Tickets views), else Màj's width
  var lastAction: Bool
  static let pr: CGFloat = 124, status: CGFloat = 150, age: CGFloat = 70
  init(width: CGFloat, lastAction: Bool = false) {
    self.lastAction = lastAction
    last = lastAction ? max(260, min(380, width * 0.26)) : Self.age
    agent = max(200, min(400, (width - Self.pr - Self.status - last) * (lastAction ? 0.36 : 0.42)))
  }
}

struct TicketTable: View {
  @Bindable var model: IDEModel
  @Environment(\.drawnStill) private var still
  var body: some View {
    let sections = model.scopeSections
    GeometryReader { g in
      let cols = Columns(width: g.size.width, lastAction: model.scope.isTickets)
      VStack(spacing: 0) {
        TableHeader(cols: cols)
        if sections.isEmpty {
          VStack(spacing: 6) {
            Text(model.query.isEmpty ? tr("Rien ici.") : tr("Aucun ticket pour ce filtre.")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text)
            Text(tr("G puis une lettre pour changer d’espace.")).font(.system(size: 12)).foregroundStyle(Ink.faint)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if still {
          VStack(spacing: 0) {
            ForEach(sections) { section in
              if sections.count > 1 || section.title != model.scope.title { GroupRow(title: section.title, count: section.rows.count) }
              ForEach(section.rows) { item in TicketRowView(model: model, item: item, cols: cols, dim: section.dim, cursor: false) }
            }
            Spacer(minLength: 0)
          }
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(sections) { section in
                  if sections.count > 1 || section.title != model.scope.title {
                    GroupRow(title: section.title, count: section.rows.count)
                  }
                  ForEach(section.rows) { item in
                    TicketRowView(model: model, item: item, cols: cols, dim: section.dim, cursor: item.topic.id == model.selectedTopic)
                      .id(item.topic.id)
                  }
                }
              }
              .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selectedTopic) { if let id = model.selectedTopic { proxy.scrollTo(id) } }
          }
        }
      }
    }
  }
}

struct TableHeader: View {
  var cols: Columns
  var body: some View {
    HStack(spacing: 0) {
      cell("Ticket", .fileText, nil, first: true)
      cell("Agent", .squareTerminal, cols.agent)
      cell("PR", .gitPullRequest, Columns.pr).demoAnchor("col-pr")
      cell("Notion", .circleDashed, Columns.status).demoAnchor("col-notion")
      cell(cols.lastAction ? tr("Dernière action") : tr("Màj"), .clock, cols.last, last: true)
    }
    .font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.muted)
    .frame(height: 34)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
  }

  @ViewBuilder
  func cell(_ title: String, _ icon: Lucide, _ width: CGFloat?, first: Bool = false, last: Bool = false) -> some View {
    let content = HStack(spacing: 7) {
      Icon(icon, size: 14, line: 1.3).foregroundStyle(Ink.faint)
      Text(title)
    }
    .padding(.leading, first ? 27 : 12)
    Group {
      if let width { content.frame(width: width, alignment: .leading) } else { content.frame(maxWidth: .infinity, alignment: .leading) }
    }
    .frame(maxHeight: .infinity)
    .overlay(alignment: .trailing) { if !last { Rectangle().fill(Ink.line).frame(width: 1) } }
  }
}

struct GroupRow: View {
  var title: String
  var count: Int
  var body: some View {
    HStack(spacing: 8) {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
      Text(verbatim: "\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.faint)
      Spacer()
    }
    .padding(.leading, 27).frame(height: 34)
    .background(Ink.side)
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
  }
}

struct TicketRowView: View {
  @Bindable var model: IDEModel
  var item: IDEModel.Item
  var cols: Columns
  var dim: Bool
  var cursor: Bool
  @State private var hover = false
  var body: some View {
    let t = item.topic
    let lead = model.lead(t)
    HStack(spacing: 0) {
      HStack(spacing: 8) {
        Circle().fill(t.unread ? Ink.blue : .clear).frame(width: 6, height: 6)
        Text(verbatim: "#\(t.id)").font(.mono(11)).foregroundStyle(Ink.faint)
        Text(t.bareTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(cursor ? Ink.bright : Ink.text).lineLimit(1)
        if let tag = t.tag { Text(tag).font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(1).layoutPriority(-1) }
      }
      .padding(.leading, 13).padding(.trailing, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 7) {
          LiveDot(color: model.stateColor(t.id) ?? Ink.faint.opacity(0.35), live: item.working).frame(width: 7)
          if let lead { KindBadge(kind: lead.kind) }
          Text(agentLabel(lead)).font(.system(size: 12.5)).foregroundStyle(lead == nil ? Ink.faint : Ink.text).lineLimit(1)
        }
        if let w = item.wait {
          // The item in front of the agent's dock: its mark and what it asks (the section already names the kind).
          HStack(spacing: 6) {
            if item.waiting > 1 { Text(tr("%d en attente ·", item.waiting)).fixedSize() }
            WaitLook.mark(w.kind, size: 13)
            Text(w.headline).lineLimit(1)
          }
          .font(.system(size: 12)).foregroundStyle(Ink.muted).padding(.leading, 14)
        } else if !cols.lastAction, !item.line.isEmpty, lead != nil || item.reason != nil || t.reminder != nil {
          Text(item.line).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1).padding(.leading, 14)
        }
      }
      .padding(.horizontal, 12).frame(width: cols.agent, alignment: .leading)
      PRCell(pr: t.prs.last).padding(.horizontal, 12).frame(width: Columns.pr, alignment: .leading)
        .demoAnchor("pr-\(t.id)")
      HStack(spacing: 6) {
        if !t.notionStatus.isEmpty { Circle().fill(Ink.status(t.notionStatus)).frame(width: 6, height: 6) }
        Text(t.notionStatus.isEmpty ? "—" : t.notionStatus).font(.system(size: 12.5)).foregroundStyle(t.notionStatus.isEmpty ? Ink.faint : Ink.text).lineLimit(1)
      }
      .padding(.horizontal, 12).frame(width: Columns.status, alignment: .leading)
      .demoAnchor("notion-\(t.id)")
      if cols.lastAction {
        LastActionCell(last: LastAction.of(t, agents: model.ballAgents), minutes: t.minutes)
          .padding(.horizontal, 12).frame(width: cols.last, alignment: .leading)
      } else {
        Text(Clock.age(t.minutes)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.faint)
          .lineLimit(1).minimumScaleFactor(0.7) // "à l’instant" on one line
          .padding(.horizontal, 12).frame(width: Columns.age, alignment: .leading)
      }
    }
    .frame(height: 54)
    .opacity(dim && !cursor ? 0.62 : 1)
    .background(cursor ? Ink.fillStrong : hover ? Ink.fill : .clear)
    .overlay(alignment: .leading) { if cursor { Rectangle().fill(Ink.blue).frame(width: 2) } }
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { model.select(t); model.openTicket(t.id, toRequest: item.reason != nil) }
    .contextMenu {
      Button(tr("Ouvrir dans un onglet")) { model.select(t); model.openTicket(t.id, toRequest: item.reason != nil) }
      Button(tr("Aperçu")) { model.select(t); model.peek = true }
    }
    .demoAnchor("row-\(t.id)")
    .help(item.line)
  }

  func agentLabel(_ a: EngineAgent?) -> String {
    guard let a else { return tr("Aucun agent") }
    if a.parentId != nil, let name = a.parentName { return "\(model.stateLabel(a)) · \(name)" }
    return model.stateLabel(a)
  }
}

// « Dernière action »: its mark, what happened and who, when; bright while it is new since the user last read the
// ticket, with how many other news came beside it; grey once read. Color only for a state (red, green, amber, cyan).
struct LastActionCell: View {
  var last: LastAction?
  var minutes: Int
  var body: some View {
    if let last {
      HStack(spacing: 7) {
        Image(systemName: Self.symbol(last.tone)).font(.system(size: 11, weight: .medium)).foregroundStyle(Self.color(last.tone))
          .frame(width: 14)
        Text(last.text).font(.system(size: 12.5, weight: last.new ? .medium : .regular))
          .foregroundStyle(last.new ? Ink.bright : Ink.muted).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
        if last.more > 0 {
          Text(verbatim: "+\(last.more)").font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(Ink.muted)
            .padding(.horizontal, 5).frame(height: 16).background(Capsule().fill(Ink.fill))
        }
        Text(Clock.age(max(0, Int(-last.date.timeIntervalSinceNow / 60)))).font(.system(size: 11.5).monospacedDigit())
          .foregroundStyle(Ink.faint).lineLimit(1).fixedSize()
      }
      .help(last.text)
    } else {
      Text(Clock.age(minutes)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.faint)
    }
  }
  static func symbol(_ tone: String) -> String {
    switch tone {
    case "status": return "arrow.left.arrow.right"
    case "comment": return "text.bubble"
    case "mention": return "at"
    case "assigned": return "person.badge.plus"
    case "reminder": return "bell"
    case "merged": return "arrow.triangle.merge"
    case "review": return "eye"
    case "red": return "xmark.octagon"
    case "green": return "checkmark.circle"
    case "asks": return "questionmark.bubble"
    case "failed": return "exclamationmark.triangle"
    case "working": return "circle.dotted"
    case "agent": return "terminal"
    default: return "doc.text"
    }
  }
  static func color(_ tone: String) -> Color {
    switch tone {
    case "red", "failed": return Ink.red
    case "green", "merged": return Ink.green
    case "asks": return Ink.amberDot
    case "working": return Ink.cyan
    default: return Ink.faint
    }
  }
}

struct PRCell: View {
  var pr: PR?
  var body: some View {
    if let pr {
      let (glyph, color): (String, Color) = switch (pr.state, pr.checks) {
      case ("merged"?, _): (tr("mergée"), Ink.muted)
      case ("closed"?, _): (tr("fermée"), Ink.faint)
      case (_, "pass"?): ("✓", Ink.green)
      case (_, "fail"?): ("✗", Ink.red)
      case (_, "pending"?): ("●", Ink.amberDot)
      default: (pr.draft == true ? tr("brouillon") : "", Ink.faint)
      }
      HStack(spacing: 6) {
        Text(verbatim: "#\(pr.number)").font(.mono(12)).foregroundStyle(Ink.text)
        Text(glyph).font(.system(size: glyph.count == 1 ? 11 : 12, weight: glyph.count == 1 ? .bold : .regular)).foregroundStyle(color)
      }
      .lineLimit(1)
    } else {
      Text("—").font(.system(size: 12.5)).foregroundStyle(Ink.faint)
    }
  }
}

struct PilotTable: View {
  @Bindable var model: IDEModel
  var body: some View {
    let list = model.scopeAgents
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text(model.scope == .pilots ? tr("Pilote") : tr("Brouillon")).padding(.leading, 27).frame(maxWidth: .infinity, alignment: .leading)
          .frame(maxHeight: .infinity).overlay(alignment: .trailing) { Rectangle().fill(Ink.line).frame(width: 1) }
        Text(tr("État")).padding(.leading, 12).frame(width: 200, alignment: .leading)
          .frame(maxHeight: .infinity).overlay(alignment: .trailing) { Rectangle().fill(Ink.line).frame(width: 1) }
        Text(tr("File")).padding(.leading, 12).frame(width: 260, alignment: .leading)
      }
      .font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.muted)
      .frame(height: 34)
      .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
      .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
      if list.isEmpty {
        VStack(spacing: 6) {
          Text(tr("Aucun pilote.")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text)
          Text(tr("Filtre des tickets (ex. by:sacha), puis ⌘⇧D pour les dépiler."))
            .font(.system(size: 12)).foregroundStyle(Ink.faint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) { ForEach(list) { a in PilotTableRow(model: model, agent: a, cursor: a.id == model.pilotCursor) } }
        }
        .scrollIndicators(.never)
      }
    }
  }
}

struct PilotTableRow: View {
  @Bindable var model: IDEModel
  var agent: EngineAgent
  var cursor: Bool
  @State private var hover = false
  var body: some View {
    let info = agent.pilot
    HStack(spacing: 0) {
      HStack(spacing: 10) {
        Icon(agent.kind == "tickets" ? .pencilLine : .network, size: 15, line: 1.35).foregroundStyle(Ink.blueLight)
        Text(model.title(agent)).font(.system(size: 13, weight: .semibold)).foregroundStyle(cursor ? Ink.bright : Ink.text).lineLimit(1)
      }
      .padding(.leading, 27).frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 7) {
        LiveDot(color: info?.paused == true ? Ink.faint : model.stateColor(agent), live: agent.status == "working").frame(width: 7)
        Text(info?.paused == true ? AgentState.paused.label : model.stateLabel(agent)).font(.system(size: 12.5)).foregroundStyle(Ink.text)
      }
      .padding(.leading, 12).frame(width: 200, alignment: .leading)
      HStack(spacing: 10) {
        if let info {
          ZStack(alignment: .leading) {
            Capsule().fill(Ink.fillStrong).frame(width: 120)
            Capsule().fill(Ink.green).frame(width: 120 * CGFloat(info.done) / CGFloat(max(1, info.total)))
          }
          .frame(width: 120, height: 5)
          Text(tr("%d sur %d", info.done, info.total)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.muted)
        } else { Text("—").foregroundStyle(Ink.faint) }
      }
      .padding(.leading, 12).frame(width: 260, alignment: .leading)
    }
    .frame(height: 54)
    .background(cursor ? Ink.fillStrong : hover ? Ink.fill : .clear)
    .overlay(alignment: .leading) { if cursor { Rectangle().fill(Ink.blue).frame(width: 2) } }
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { model.pilotCursor = agent.id; model.open(page: .pilot(agent.id)) }
    .contextMenu {
      Button(tr("Ouvrir")) { model.open(page: .pilot(agent.id)) }
      Button(tr("Archiver") + "  ⌘⌫") { model.archive(agent.id) }
    }
  }
}

// Espace on a row: the ticket beside the table, read without opening a tab.
struct PeekPanel: View {
  @Bindable var model: IDEModel
  var topic: Topic
  var body: some View {
    let lead = model.lead(topic)
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 10) {
          Text(tr("Aperçu")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
          Spacer()
          HStack(spacing: 5) { Kbd("↵"); Text(tr("ouvrir")) }
          HStack(spacing: 5) { Kbd(tr("Espace")); Text(tr("fermer")) }
        }
        .font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        VStack(alignment: .leading, spacing: 10) {
          Text(topic.bareTitle).font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.bright)
            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
          TicketMeta(model: model, topic: topic, cwd: lead?.cwd)
        }
        if let lead {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
              LiveDot(color: model.stateColor(lead), live: lead.status == "working").frame(width: 7)
              Text("\(model.title(lead)) · \(model.stateLabel(lead))").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(1)
            }
            if let s = lead.suite { Text(s).font(.system(size: 13)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true) }
          }
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.side))
          .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.line))
        }
        SummaryCard(summary: model.summaries[topic.id], unread: topic.unread)
          .task(id: topic.id) { for await s in Summaries.watch(topic.id) { model.summaries[topic.id] = s } }
        if !topic.prs.isEmpty {
          VStack(alignment: .leading, spacing: 2) {
            Text("Pull requests").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted).padding(.horizontal, 8)
            ForEach(topic.prs, id: \.url) { pr in PRRow(pr: pr) { if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) } } }
          }
          .padding(.horizontal, -8)
        }
      }
      .padding(20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(.never)
    .background(Ink.bg)
  }
}

// MARK: breadcrumb

struct Crumb {
  var icon: Lucide?
  var pilot = false
  var title: String
  var action: () -> Void
}

struct Crumbs<Trailing: View>: View {
  var parent: Crumb
  var id: Int?
  var title: String
  @ViewBuilder var trailing: Trailing
  @State private var hover = false
  var body: some View {
    HStack(spacing: 8) {
      Button(action: parent.action) {
        HStack(spacing: 7) {
          if parent.pilot { Icon(.network, size: 15, line: 1.35).foregroundStyle(Ink.blueLight) }
          else if let i = parent.icon { Icon(i, size: 15, line: 1.35).foregroundStyle(hover ? Ink.bright : Ink.muted) }
          Text(parent.title).foregroundStyle(hover ? Ink.bright : Ink.muted).lineLimit(1)
        }
        .padding(.horizontal, 7).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fill : .clear))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hover = $0 }
      .help(tr("Revenir") + "  ⌘[")
      Icon(.chevronRight, size: 14, line: 1.4).foregroundStyle(Ink.faint)
      if let id { Text(verbatim: "#\(id)").font(.mono(12)).foregroundStyle(Ink.faint).padding(.leading, 2) }
      Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(1)
      Spacer(minLength: 16)
      trailing
    }
    .font(.system(size: 13.5))
    .padding(.leading, 13).padding(.trailing, 14)
    .frame(height: 52)
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
  }
}

// MARK: a ticket's page

struct TicketPage: View {
  @Bindable var model: IDEModel
  @AppStorage("inspectorWidth") private var inspector = 300.0
  var body: some View {
    VStack(spacing: 0) {
      if let t = model.topic {
        let pilot = model.parentPilot(of: t.id).flatMap { model.agent($0) }
        let parent = pilot.map { p in Crumb(pilot: true, title: model.title(p)) { model.open(page: .pilot(p.id)) } }
          ?? { let home = model.railSpace ?? model.home(t)?.space ?? .waiting // the space the rail lights, so both say the same
            return Crumb(icon: home.lucide, title: home.isTickets ? "Tickets" : home.title) { model.openSpace(home) } }()
        Crumbs(parent: parent, id: t.id, title: t.bareTitle) {
          HStack(spacing: 8) {
            Button { model.openNotion() } label: {
              HStack(spacing: 3) { Text("Notion"); Icon(.arrowUpRight, size: 13, line: 1.5) }
                .font(.system(size: 12.5)).foregroundStyle(Ink.blueLight).padding(.horizontal, 6)
            }
            .buttonStyle(.plain)
            ForEach(Array(model.topicActions.filter { $0.group == "Statut" }.prefix(2))) { a in
              GhostButton(title: a.label, key: a.key) { model.perform(a) }
            }
            GhostButton(title: "Actions", key: "⌘K") { model.togglePalette() }
          }
        }
        AgentTabs(model: model)
        HStack(spacing: 0) {
          VStack(spacing: 0) {
            if let id = model.shownTab {
              if let a = model.agent(id) { AgentBand(model: model, agent: a) }
              TranscriptView(model: model, agentId: id).id(id)
                .task(id: id) { if model.activeTab != id { await model.open(id) } }
              DecisionDock(model: model, agentId: id)
              if let activity = model.activities[id] { ActivityLine(activity: activity) }
              Composer(model: model, agentId: id)
            } else {
              NoAgent(model: model)
            }
          }
          .frame(minWidth: 420, maxWidth: .infinity)
          Splitter(width: $inspector, range: 240...440, standard: 300, grows: .leading)
          VStack(spacing: 0) {
            if let p = pilot { PilotCard(model: model, pilot: p, current: t.id).padding([.horizontal, .top], 12) }
            Inspector(model: model)
          }
          .frame(width: inspector)
          .background(Ink.side)
        }
        // The ticket's screenshots, for its page and its side column; again on each new one (IDEModel.apply).
        Color.clear.frame(width: 0, height: 0).task(id: t.id) { await model.loadShots(t.id) }
        // Its branch while it has no PR: again as its agents move (a commit, a push).
        Color.clear.frame(width: 0, height: 0).task(id: "\(t.id)-\(t.prs.count)-\(model.agents(of: t.id).map(\.lastSeq).reduce(0, +))") {
          if t.prs.isEmpty { await model.loadBranch(t.id) }
        }
      } else {
        Text(tr("Ce ticket n’est plus dans l’inbox.")).foregroundStyle(Ink.faint).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

// The ticket's own views, under its breadcrumb: the ticket, then one per open agent; + starts one.
struct AgentTabs: View {
  @Bindable var model: IDEModel
  var body: some View {
    HStack(spacing: 22) {
      UnderTab(title: "Ticket", icon: .fileText, dot: nil, live: false, active: model.shownTab == nil, help: tr("Le ticket : résumé et historique") + "  ⌘1") { model.showTicket() }
      ForEach(Array(model.topicTabs.enumerated()), id: \.element.id) { i, a in
        UnderTab(title: model.title(a), icon: nil, dot: model.stateColor(a), badge: model.waiting(a.id).count, live: a.status == "working", active: a.id == model.shownTab,
                 help: "\(model.title(a)) · \(AgentLook.kind(a.kind)), \(model.stateLabel(a))" + (i < 8 ? "  ⌘\(i + 2)" : "")) { model.show(a.id) }
          .contextMenu {
            Button(tr("Fermer l’onglet")) { model.close(a.id) }
            Button(tr("Fermer les autres onglets")) { model.closeOthers(a.id) }
            Divider()
            Button(tr("Arrêter l’agent"), role: .destructive) { model.kill(a.id) }
          }
          .onMiddleClick { model.close(a.id) }
      }
      Menu {
        Button(tr("Discussion")) { model.start("chat") }
        Button(tr("Analyser (lecture seule)")) { model.start("analyse") }
        Button(tr("Corriger")) { model.start("fix") }
      } label: {
        Icon(.plus, size: 15, line: 1.45).foregroundStyle(Ink.muted)
          .frame(width: 24, height: 24).contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .padding(.leading, -8)
      .help(tr("Lancer un agent sur le ticket"))
      Spacer()
    }
    .padding(.horizontal, 20)
    .frame(height: 42)
    .background(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) } // under the active tab's underline, which covers it
  }
}

struct UnderTab: View {
  var title: String
  var icon: Lucide?
  var dot: Color?
  var badge = 0 // what it holds for the user: requests and open cards
  var live: Bool
  var active: Bool
  var help: String
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if let icon { Icon(icon, size: 14, line: 1.3).foregroundStyle(active ? Ink.bright : Ink.faint) }
        if let dot { LiveDot(color: dot, live: live).frame(width: 7) }
        Text(title.count > 34 ? title.prefix(33) + "…" : title) // capped by hand: a frame would stretch the tab
          .font(.system(size: 12.5, weight: active ? .semibold : .medium)).foregroundStyle(active ? Ink.bright : hover ? Ink.text : Ink.muted)
          .lineLimit(1)
        if badge > 0 {
          Text("\(badge)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.muted)
            .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(Ink.fillStrong))
        }
      }
      .frame(maxHeight: .infinity)
      .overlay(alignment: .bottom) { if active { Capsule().fill(Ink.bright).frame(height: 2) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize(horizontal: true, vertical: false)
    .onHover { hover = $0 }
    .help(help)
  }
}

// A ticket run by a pilot: the pilot's queue above the ticket's actions, the ticket in it marked.
struct PilotCard: View {
  @Bindable var model: IDEModel
  var pilot: EngineAgent
  var current: Int
  var body: some View {
    let items = model.queues[pilot.id]?.waves.flatMap(\.items) ?? []
    let i = items.firstIndex { $0.topicId == current }
    let item = i.map { items[$0] }
    VStack(alignment: .leading, spacing: 10) {
      Button { model.open(page: .pilot(pilot.id)) } label: {
        HStack(spacing: 7) {
          Icon(.network, size: 14, line: 1.3).foregroundStyle(Ink.blueLight)
          Text(model.title(pilot)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(1)
          Spacer(minLength: 8)
          if let i { Text(tr("%d sur %d", i + 1, items.count)).font(.system(size: 11.5)).foregroundStyle(Ink.faint).monospacedDigit() }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(tr("Ouvrir le pilote et toute sa file") + "  ⌘[")
      if !items.isEmpty { Progress(items: items) }
      if let item { Verdict(item: item) }
      if let i {
        HStack(spacing: 8) {
          Neighbour(model: model, item: i > 0 ? items[i - 1] : nil, forward: false)
          Neighbour(model: model, item: i + 1 < items.count ? items[i + 1] : nil, forward: true)
        }
      }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.bg))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.line))
    .task(id: pilot.id) { await model.refreshQueue(pilot.id) }
  }

  // The queue in one line: a segment per ticket, its colour its state.
  struct Progress: View {
    var items: [PilotItem]
    var body: some View {
      HStack(spacing: 2) {
        ForEach(items) { item in
          Capsule().fill(color(item)).frame(height: 3)
        }
      }
    }
    func color(_ item: PilotItem) -> Color {
      switch item.phase {
      case .handled: Ink.green.opacity(0.75)
      case .skipped: Ink.faint.opacity(0.5)
      case .working: Ink.cyan
      case .waiting: Ink.amber
      case .reported: Ink.blueLight
      case .todo: Ink.line
      }
    }
  }

  // What the pilot says of this ticket, whole: the only line of its queue that is about it.
  struct Verdict: View {
    var item: PilotItem
    var body: some View {
      let (label, color): (String, Color) = switch item.phase {
      case .handled: (item.note ?? tr("Traité"), Ink.green)
      case .skipped: (item.note ?? tr("Passé"), Ink.muted)
      case .working: (tr("Un agent y travaille"), Ink.cyan)
      case .waiting: (item.childStatus == "failed" ? tr("En échec") : tr("T’attend"), Ink.amber)
      case .reported: (tr("A fini, le pilote lit son rapport"), Ink.blueLight)
      case .todo: (tr("Pas encore lancé"), Ink.muted)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(label).font(.system(size: 12.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        if item.afterTopic != nil || !item.area.isEmpty {
          HStack(spacing: 6) {
            if let after = item.afterTopic { Text(tr("après #%d", after)) }
            if let zone = item.zone { Text(zone).font(.mono(10.5)).lineLimit(1).truncationMode(.middle) }
          }
          .font(.system(size: 11)).foregroundStyle(Ink.faint)
        }
      }
    }
  }

  // The ticket before or after this one in the queue: opens in this tab, so walking a queue keeps one tab.
  struct Neighbour: View {
    @Bindable var model: IDEModel
    var item: PilotItem?
    var forward: Bool
    @State private var hover = false
    var body: some View {
      Button { if let item { model.stepQueue(to: item) } } label: {
        HStack(spacing: 5) {
          if !forward { Icon(.chevronLeft, size: 13, line: 1.5) }
          if let item {
            Text(verbatim: "#\(item.topicId)").font(.mono(10.5)).foregroundStyle(Ink.faint)
            Text(item.title ?? "").lineLimit(1)
          } else { Text(forward ? tr("Fin de la file") : tr("Début de la file")).foregroundStyle(Ink.faint) }
          if forward { Spacer(minLength: 0); Icon(.chevronRight, size: 13, line: 1.5) }
        }
        .font(.system(size: 11.5)).foregroundStyle(hover && item != nil ? Ink.bright : Ink.muted)
        .padding(.horizontal, 8).frame(height: 28).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover && item != nil ? Ink.fill : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.line))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(item == nil)
      .onHover { hover = $0 }
      .help(forward ? tr("Ticket suivant de la file") + "  ⌥⌘↓" : tr("Ticket précédent de la file") + "  ⌥⌘↑")
    }
  }
}

// MARK: a pilot's page

struct PilotPage: View {
  @Bindable var model: IDEModel
  var pilotId: Int
  @AppStorage("pilotInspectorWidth") private var inspector = 330.0
  var body: some View {
    let a = model.agent(pilotId)
    let drafter = a?.kind == "tickets"
    VStack(spacing: 0) {
      Crumbs(parent: Crumb(icon: Scope.pilots.lucide, title: tr("Pilotes")) {
               model.setScope(.pilots)
             },
             id: nil, title: a.map { model.title($0) } ?? "") {
        if let a, a.status != "ended" {
          HStack(spacing: 8) {
            if let info = a.pilot {
              // Its queue all handled: archiving is offered, never done for the user.
              if info.total > 0, info.done >= info.total, a.status != "working" {
                Text(tr("File terminée")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
              } else {
                GhostButton(title: info.paused ? tr("Reprendre") : tr("Pause"), key: "") { model.setPilot(pilotId, paused: !info.paused) }
                GhostButton(title: tr("Arrêter le pilote"), key: "") { model.stop(pilotId) }
              }
            }
            if a.status != "working" && a.status != "preparing" { GhostButton(title: tr("Archiver"), key: "⌘⌫") { model.archive(pilotId) } }
          }
        }
      }
      HStack(spacing: 0) {
        PilotPane(model: model, pilotId: pilotId, header: false).frame(minWidth: 420, maxWidth: .infinity)
        Splitter(width: $inspector, range: 260...460, standard: 330, grows: .leading)
        Group { if drafter { DraftInspector() } else { PilotInspector(model: model, pilotId: pilotId, controls: false) } }
          .frame(width: inspector)
          .background(Ink.side)
      }
    }
  }
}

// The assistant: today's conversation, and the day's brief beside it (each ticket opens in its tab).
struct AssistantPage: View {
  @Bindable var model: IDEModel
  var agentId: Int
  @AppStorage("assistantInspectorWidth") private var inspector = 340.0
  var body: some View {
    VStack(spacing: 0) {
      Crumbs(parent: Crumb(icon: .messagesSquare, title: "Crew") {}, id: nil,
             title: model.agent(agentId).map { model.conversationTitle($0) } ?? "Crew") {
        Text(model.agent(agentId).map { Conversations.when($0.lastDate ?? $0.startedDate) } ?? "").font(.system(size: 12)).foregroundStyle(Ink.faint)
      }
      HStack(spacing: 0) {
        ConversationList(model: model, current: agentId).frame(width: 256).background(Ink.side)
          .overlay(alignment: .trailing) { Rectangle().fill(Ink.line).frame(width: 1) }
        VStack(spacing: 0) {
          if let a = model.agent(agentId) { ConversationBand(model: model, agent: a) }
          PilotPane(model: model, pilotId: agentId, header: false)
        }
        .frame(minWidth: 420, maxWidth: .infinity)
        Splitter(width: $inspector, range: 280...480, standard: 340, grows: .leading)
        BriefPanel(model: model).frame(width: inspector).background(Ink.side)
      }
    }
  }
}

struct BriefPanel: View {
  @Bindable var model: IDEModel
  var body: some View {
    let brief = model.brief
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack(spacing: 6) {
          Text(tr("Ta journée")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.bright)
          if brief.count > 0 { Text(verbatim: "\(brief.count)").font(.system(size: 12)).foregroundStyle(Ink.faint) }
        }
        if brief.sections.isEmpty {
          Text(tr("Rien ne t’attend aujourd’hui.")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
        }
        ForEach(brief.sections) { s in
          VStack(alignment: .leading, spacing: 0) {
            Text(s.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted).padding(.bottom, 4)
            ForEach(s.items) { item in BriefRow(model: model, item: item) }
          }
        }
        Text(tr("Calculé depuis l’inbox, sans IA : demande à l’assistant de l’ordonner ou de t’expliquer un ticket."))
          .font(.system(size: 11)).foregroundStyle(Ink.faint).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 2)
      }
      .padding(.horizontal, 18).padding(.vertical, 16)
      .demoAnchor("brief")
    }
    .scrollIndicators(.never)
  }
}

// A brief's line: the dot and title, then its number and why, both lined up on the title.
struct BriefRow: View {
  @Bindable var model: IDEModel
  var item: DailyBrief.Item
  @State private var hover = false
  var body: some View {
    HStack(alignment: .top, spacing: 9) {
      Circle().fill(model.stateColor(item.topic.id) ?? Ink.faint.opacity(0.4)).frame(width: 6, height: 6).frame(height: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text(item.topic.bareTitle).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text).lineLimit(1)
          .frame(height: 18)
        HStack(spacing: 5) {
          Text(verbatim: "#\(item.topic.id)").font(.mono(10.5))
          if !item.line.isEmpty { Text(verbatim: "·").opacity(0.7); Text(item.line) }
        }
        .font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(1)
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { model.openTicket(item.topic.id, toRequest: true) }
    .help(tr("Ouvrir #%d dans son onglet", item.topic.id))
    .padding(.horizontal, -8)
  }
}

// MARK: keys along the card's bottom

struct KeyBar: View {
  @Bindable var model: IDEModel
  var body: some View {
    HStack(spacing: 16) {
      if model.gPending {
        Text("G … ").font(.mono(11.5, .semibold)).foregroundStyle(Ink.bright)
        key("A", Scope.waiting.title); key("L", Scope.later.title); key("T", "Tickets"); key("N", Scope.new.title); key("E", Scope.doing.title)
        key("F", Scope.todo.title); key("R", Scope.prs.title); key("P", Scope.pilots.title)
        Spacer()
        key("Esc", tr("annuler"))
      } else {
        Text(context).foregroundStyle(Ink.faint).lineLimit(1)
        // The Claude plan's usage, quiet, at the foot of every page.
        if let week = model.usage?.sevenDay { UsageGauge(label: tr("Claude 7 j"), window: week).padding(.leading, 8) }
        if let hours = model.usage?.fiveHour { UsageGauge(label: "5 h", window: hours) }
        Spacer()
        switch model.page {
        case .space:
          key("J K", tr("naviguer"))
          key("↵", tr("ouvrir"))
          if model.scope != .pilots { key(tr("Espace"), tr("aperçu")); key("/", tr("filtrer")) }
          key("G", tr("espace"))
        case .ticket:
          key("⌘[", tr("retour")); key("⌃⇥", tr("onglet suivant")); key("⌘W", tr("fermer")); key("⌘K", tr("actions"))
        case .pilot where model.onAssistant:
          key("⇧⌘J", tr("nouvelle")); key("⌥⌘↑↓", tr("conversation"))
          key("⌃⇥", tr("onglet suivant")); key("⌘W", tr("fermer"))
        case .pilot:
          key("⌘[", tr("retour")); key("⌃⇥", tr("onglet suivant")); key("⌘W", tr("fermer"))
        case .settings:
          if model.settingsEdit != nil { key("↵", tr("enregistrer")); key("Esc", tr("annuler")) }
          else { key("⌃⇥", tr("onglet suivant")); key("⌘W", tr("fermer")) }
        case .network:
          key("F", tr("ajuster")); key("L", tr("libellés")); key("⌃⇥", tr("onglet suivant")); key("⌘W", tr("fermer"))
        }
      }
    }
    .font(.system(size: 12))
    .foregroundStyle(Ink.muted)
    .padding(.horizontal, 16).frame(height: 32)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
  }

  var context: String {
    switch model.page {
    case .space: return model.scope.isTickets ? "Tickets · \(model.scope.title)" : model.scope.title
    case .ticket(let id):
      if let p = model.parentPilot(of: id).flatMap({ model.agent($0) }) { return tr("#%d · ouvert depuis %@", id, model.title(p)) }
      return "#\(id)"
    case .pilot(let id) where model.agent(id)?.kind == "assistant": return "Crew · " + (model.agent(id).map { model.conversationTitle($0) } ?? "")
    case .pilot(let id): return model.agent(id).map { tr("Pilote · %@", model.title($0)) } ?? ""
    case .settings: return tr("Réglages")
    case .network: return "Network"
    }
  }

  func key(_ k: String, _ label: String) -> some View {
    HStack(spacing: 5) { Kbd(k); Text(label) }
  }
}

// T'attend empty: what runs instead of a blank page, each line one click from its ticket.
struct CalmPane: View {
  @Bindable var model: IDEModel
  var body: some View {
    let working = model.agents.filter { $0.status == "working" && $0.topicId != nil }
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        VStack(alignment: .leading, spacing: 6) {
          Text(tr("Rien ne t’attend.")).font(.system(size: 20, weight: .semibold)).foregroundStyle(Ink.bright)
          Text(working.isEmpty ? tr("Aucun agent ne travaille.") : working.count == 1 ? tr("Un agent travaille.") : tr("%d agents travaillent.", working.count))
            .font(.system(size: 13)).foregroundStyle(Ink.muted)
        }
        if !working.isEmpty {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(working) { a in
              let t = model.topics.first { $0.id == a.topicId }
              Button { if let t { model.select(t); model.open(page: .ticket(t.id)) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                  LiveDot(color: Ink.cyan, live: true).frame(width: 7)
                  Text(verbatim: "#\(a.topicId ?? 0)").font(.mono(11)).foregroundStyle(Ink.faint)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(t?.bareTitle ?? model.title(a)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(1)
                    if let s = a.suite { Text(s).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1) }
                  }
                  Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
              }
              .buttonStyle(HoverRow())
            }
          }
        }
        HStack(spacing: 14) {
          HStack(spacing: 5) { Kbd("G"); Kbd("T"); Text(tr("tickets")) }
          HStack(spacing: 5) { Kbd("G"); Kbd("P"); Text(tr("pilotes")) }
          HStack(spacing: 5) { Kbd("⌘N"); Text(tr("nouveau ticket")) }
        }
        .font(.system(size: 12)).foregroundStyle(Ink.muted)
      }
      .frame(maxWidth: IDEModel.measure, alignment: .leading)
      .padding(.horizontal, 32).padding(.top, 56)
      .frame(maxWidth: .infinity)
    }
    .scrollIndicators(.never)
  }
}

extension Scope {
  // Its Lucide icon, on the rail, its tab and its page.
  var lucide: Lucide {
    switch self {
    case .waiting: return .messageSquareDot
    case .later: return .clock
    case .new, .doing, .todo: return .inbox
    case .prs: return .gitPullRequest
    case .pilots: return .network
    }
  }
}

// MARK: the assistant's ticket cards

// Tickets the assistant shows, in its groups, on one surface: each drawn from the inbox's own data (state, PRs with
// CI and review, its agent, a reminder), the assistant's note under its title. A click opens its tab; on hover, its
// quick actions. Groups part on a hairline; rows part on air only, so the board reads as one list, not a wall of boxes.
struct TicketBoard: View {
  @Bindable var model: IDEModel
  var groups: [TicketGroup]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.element.id) { gi, g in
        let rows = g.items.compactMap { e in model.topics.first { $0.id == e.topicId }.map { (e, $0) } }
        if gi > 0 { Rectangle().fill(Ink.line).frame(height: 1).padding(.top, 6) }
        HStack(spacing: 6) {
          Text(g.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
          Text(verbatim: "\(rows.count)").font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
        ForEach(rows, id: \.0.id) { entry, t in TicketCardRow(model: model, topic: t, note: entry.note) }
      }
    }
    .padding(.bottom, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
  }
}

// A pilot the assistant's card started: in the same box as its ticket cards, one row with its name, its progress and
// state, and Ouvrir (always shown: it is the link the user came for). A click on the row opens it too.
struct PilotStartedCard: View {
  @Bindable var model: IDEModel
  var pilotId: Int
  var name: String
  @State private var hover = false
  var body: some View {
    let a = model.agent(pilotId)
    VStack(alignment: .leading, spacing: 0) {
      Text(tr("Pilote lancé")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
      HStack(alignment: .center, spacing: 10) {
        LiveDot(color: a.map { $0.status == "ended" ? Ink.faint.opacity(0.4) : Ink.blue } ?? Ink.faint.opacity(0.4), live: a?.status == "working")
          .frame(width: 7, height: 20)
        VStack(alignment: .leading, spacing: 2) {
          Text(a?.pilot?.name ?? name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(1)
          HStack(spacing: 6) {
            if let p = a?.pilot {
              Text(tr("%d/%d tickets", p.done, p.total)).foregroundStyle(Ink.faint)
              Text(verbatim: "·").foregroundStyle(Ink.faint.opacity(0.7))
            }
            if let a { Text(model.stateLabel(a)).foregroundStyle(Ink.muted) }
          }
          .font(.system(size: 11.5)).lineLimit(1)
        }
        Spacer(minLength: 8)
        CardAction(title: tr("Ouvrir"), key: "") { model.focusPilot(pilotId) }
      }
      .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 7)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fill : .clear))
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture { model.focusPilot(pilotId) }
      .help(tr("Ouvrir le pilote dans son onglet"))
      .padding(.horizontal, 4).padding(.bottom, 6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
  }
}

// One ticket: its state dot and title, its PRs and reminder on the right (a column down the board, quick to scan),
// the assistant's note right under the title (what to do), then a quiet line: number, agent, Notion status.
struct TicketCardRow: View {
  @Bindable var model: IDEModel
  var topic: Topic
  var note: String
  @State private var hover = false
  var body: some View {
    let t = topic
    let lead = model.lead(t)
    let openPRs = t.prs.filter { $0.state == "open" || $0.state == nil }
    let shownPRs = openPRs.isEmpty ? Array(t.prs.suffix(1)) : openPRs
    let reminder = t.reminder.flatMap { $0.firedAt == nil ? $0 : nil }
    HStack(alignment: .top, spacing: 10) {
      LiveDot(color: model.stateColor(t.id) ?? Ink.faint.opacity(0.4), live: lead?.status == "working")
        .frame(width: 7, height: 20)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 10) {
          Text(t.bareTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(1)
          Spacer(minLength: 12)
          HStack(spacing: 5) {
            ForEach(shownPRs, id: \.number) { pr in PRPill(pr: pr) }
            if let r = reminder {
              Pill { Icon(.clock, size: 11, line: 1.5); Text(r.kind == "prod" ? tr("en prod") : r.when()) }
                .help(r.kind == "prod" ? tr("Rappel à la mise en prod") : tr("Rappel"))
            }
          }
          .fixedSize()
        }
        .frame(height: 20)
        if !note.isEmpty {
          Text(InboxLinksView.attributed(note, model: model, size: 13)).foregroundStyle(Ink.text)
            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 8)
        }
        HStack(spacing: 6) {
          Text(verbatim: "#\(t.id)").font(.mono(11)).foregroundStyle(Ink.faint)
          if let lead {
            KindBadge(kind: lead.kind)
            let state = model.agentState(lead)
            // What waits on the user reads a step brighter; the rest stays metadata.
            Text(state.label).foregroundStyle(state.quiet ? Ink.faint : Ink.muted)
              .fontWeight(state.quiet ? .regular : .medium)
          }
          if !t.notionStatus.isEmpty { dot; Text(t.notionStatus).foregroundStyle(Ink.faint) }
          Spacer(minLength: 8)
          HStack(spacing: 4) {
            CardAction(title: tr("Ouvrir"), key: "") { model.open(page: .ticket(t.id)) }
            if let pr = openPRs.first, let url = URL(string: pr.url) { CardAction(title: "PR ↗", key: "") { NSWorkspace.shared.open(url) } }
            if !t.closed {
              CardAction(title: tr("Plus tard…"), key: "") { model.remindDraft = .init(topic: t.id, line: "") }
              CardAction(title: tr("Terminé"), key: "") { model.setState(t.id, "done", tr("→ Terminé")) }
            }
          }
          .opacity(hover ? 1 : 0).allowsHitTesting(hover)
        }
        .font(.system(size: 11.5)).lineLimit(1)
        .frame(height: 22)
      }
    }
    .padding(.leading, 12).padding(.trailing, 10).padding(.top, 7).padding(.bottom, 3)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fill : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { model.open(page: .ticket(t.id)) }
    .help(tr("Ouvrir #%d dans son onglet", t.id))
    .padding(.horizontal, 4)
  }

  var dot: some View { Text(verbatim: "·").foregroundStyle(Ink.faint.opacity(0.7)) }
}

// A PR as a pill: its number, CI, review. Color only for what is a state (CI red or green, changes asked); an open PR
// with no review yet says nothing more (the tooltip does).
struct PRPill: View {
  var pr: PR
  var body: some View {
    Pill {
      Icon(.gitPullRequest, size: 11, line: 1.5)
      Text(verbatim: "#\(pr.number)").font(.mono(11))
      if pr.state == "merged" { Text(tr("mergée")) }
      else if pr.state == "closed" { Text(tr("fermée")) }
      else {
        if pr.draft == true { Text(tr("brouillon")) }
        switch pr.checks {
        case "pass": Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.green)
        case "fail": Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.red)
        case "pending": Image(systemName: "circle.dotted").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.faint)
        default: EmptyView()
        }
        switch pr.review {
        case "approved": Text(tr("approuvée")).foregroundStyle(Ink.green)
        case "changes": Text(tr("changements")).foregroundStyle(Ink.amber)
        default: EmptyView()
        }
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) } }
    .help(help)
  }

  var help: String {
    var parts = ["PR #\(pr.number)"]
    if pr.state == "merged" { parts.append(tr("mergée")) } else if pr.state == "closed" { parts.append(tr("fermée")) } else {
      if pr.draft == true { parts.append(tr("brouillon")) }
      switch pr.checks { case "pass": parts.append(tr("CI verte")); case "fail": parts.append(tr("CI rouge")); case "pending": parts.append(tr("CI en cours")); default: break }
      switch pr.review { case "approved": parts.append(tr("approuvée")); case "changes": parts.append(tr("changements demandés")); default: parts.append(tr("en revue")) }
    }
    return tr("%@ : ouvrir sur GitHub", parts.joined(separator: " · "))
  }
}

struct Pill<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    HStack(spacing: 4) { content }
      .font(.system(size: 11.5)).foregroundStyle(Ink.muted)
      .padding(.horizontal, 6).frame(height: 20)
      .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.fill))
  }
}

struct CardAction: View {
  var title: String
  var key: String
  var action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(hover ? Ink.bright : Ink.text)
        .padding(.horizontal, 7).frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Ink.fillStrong : Ink.fill))
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}

// A note's ticket numbers as links too (the board's notes, outside MarkdownView).
enum InboxLinksView {
  @MainActor static func attributed(_ s: String, model: IDEModel, size: CGFloat = 12.5) -> AttributedString {
    MarkdownView.inline(InboxLinks.link(s, topics: model.topicIds, prs: model.prURLs), size: size)
  }
}

// Drawn offscreen (--render-board): ImageRenderer leaves scroll views empty, so lists draw their rows in place.
private struct DrawnStillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var drawnStill: Bool {
    get { self[DrawnStillKey.self] }
    set { self[DrawnStillKey.self] = newValue }
  }
}
