import AppKit
import InboxCore
import InboxUI
import SwiftUI

// Crew in the menu bar: its crow (Resources/MenuBarIcon, cut from the app icon), one dot while something waits on the user,
// a "!" while the engine is down (InboxCore MenuBarState); all monochrome. Its menu is native and only shows: T’attend, the PRs ready to
// merge, the unread tickets, the agents at work. Every line opens Crew where it belongs; a request is never answered
// from here, its agent opens so the user reads its context first.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
  static var shared: MenuBar?
  static var reopen: (() -> Void)? // the window, opened again when the user closed it

  let model: IDEModel
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

  static let crow: NSImage? = {
    let image = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png").flatMap(NSImage.init(contentsOf:))
      ?? NSImage(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/MenuBarIcon.png").standardized)
    image?.size = NSSize(width: 18, height: 18)
    return image
  }()

  init(model: IDEModel) {
    self.model = model
    super.init()
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    item.menu = menu
    watch()
    // Its window closed, Crew leaves the Dock and ⌘Tab: the engine runs on, the crow stays.
    NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
      let closing = note.object as? NSWindow
      MainActor.assumeIsolated {
        let left = NSApp.windows.filter { $0 !== closing && $0.isVisible && $0.canBecomeMain }.count
        if !MenuBarState.inDock(visibleWindows: left) { NSApp.setActivationPolicy(.accessory) }
      }
    }
  }

  // Redrawn whenever what it shows changes.
  func watch() {
    withObservationTracking { draw() } onChange: { [weak self] in
      DispatchQueue.main.async { self?.watch() }
    }
  }

  var waitingRows: [IDEModel.Item] { model.sections(for: .waiting).filter { !$0.dim }.flatMap(\.rows) }
  var working: [EngineAgent] { model.agents.filter { ["working", "preparing"].contains($0.status) } }

  func draw() {
    let rows = waitingRows, busy = working, connected = model.connected
    item.button?.image = Self.image(MenuBarState.mark(waiting: rows.count, connected: connected))
    item.button?.toolTip = MenuBarState.tooltip(waiting: rows.count, working: busy.count, connected: connected)
    item.button?.setAccessibilityLabel(item.button?.toolTip)
  }

  // A template image: macOS paints it in the bar's own color (white on a dark bar, black on a light one), so it stays
  // monochrome and always visible. One full dot: something waits on the user.
  static func image(_ mark: MenuBarMark) -> NSImage {
    let d: CGFloat = 6, lead: CGFloat = 3
    let bang = NSAttributedString(string: "!", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .heavy), .foregroundColor: NSColor.black])
    let width: CGFloat = 18 + (mark == .calm ? 0 : lead + (mark == .down ? bang.size().width : d))
    let image = NSImage(size: NSSize(width: ceil(width), height: 18), flipped: false) { _ in
      Self.crow?.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
      switch mark {
      case .calm: break
      case .down: bang.draw(at: NSPoint(x: 18 + lead, y: (18 - bang.size().height) / 2))
      case .waiting:
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: 18 + lead, y: (18 - d) / 2, width: d, height: d)).fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  // MARK: the menu, built each time it opens

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    if !model.connected {
      menu.addItem(header(tr("Moteur arrêté")))
      menu.addItem(action(tr("Relancer le moteur")) { Self.restartEngine() })
      menu.addItem(.separator())
    }
    menu.addItem(action(tr("Demander à Crew…"), key: "j") { [model] in Self.front(); model.openAssistant() })

    menu.addItem(.separator())
    let rows = waitingRows
    menu.addItem(header(rows.isEmpty ? tr("À moi") : tr("À moi · %d", rows.count)))
    if rows.isEmpty { menu.addItem(note(tr("Rien ne t’attend"))) }
    for row in rows {
      menu.addItem(action("#\(row.topic.id) · \(row.line)") { [model] in
        Self.front(); model.openTicket(row.topic.id, toRequest: true)
      })
    }

    let ready = model.topics.compactMap { t in DailyBrief.ready(t).map { (t, $0) } }
    if !ready.isEmpty {
      menu.addItem(.separator())
      menu.addItem(header(tr("Prêtes à merger")))
      for (t, pr) in ready {
        menu.addItem(action("#\(pr.number) · \(pr.title ?? t.bareTitle)  ↗") {
          if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
        })
      }
    }

    let unread = model.count(.new)
    if unread > 0 {
      menu.addItem(.separator())
      menu.addItem(action(unread == 1 ? tr("1 nouveau ticket pour toi") : tr("%d nouveaux tickets pour toi", unread)) { [model] in
        Self.front(); model.setScope(.new)
      })
    }

    let busy = working.sorted { ($0.startedDate ?? .distantPast) < ($1.startedDate ?? .distantPast) }
    if !busy.isEmpty {
      menu.addItem(.separator())
      menu.addItem(header(tr("Au travail · %d", busy.count)))
      for a in busy.prefix(3) {
        let since = (Clock.parse(a.statusAt ?? a.startedAt)).map { "  " + Clock.ago($0) } ?? ""
        let what = a.suite ?? model.title(a)
        menu.addItem(action((a.topicId.map { "#\($0) · " } ?? "") + what + since) { [model] in
          Self.front()
          if let t = a.topicId { model.pendingAgent[t] = a.id; model.openTicket(t, toRequest: false) } else { model.open(page: .pilot(a.id)) }
        })
      }
      if busy.count > 3 { menu.addItem(note(tr("+%d autres", busy.count - 3))) }
    }

    menu.addItem(.separator())
    menu.addItem(action(tr("Ouvrir Crew")) { Self.front() })
    menu.addItem(action(tr("Quitter Crew"), key: "q") { NSApp.terminate(nil) })
  }

  func header(_ title: String) -> NSMenuItem {
    if #available(macOS 14, *) { return .sectionHeader(title: title) }
    return note(title)
  }

  func note(_ title: String) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    i.isEnabled = false
    return i
  }

  func action(_ title: String, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
    let i = ClosureItem(title: Self.clip(title), run: run)
    i.keyEquivalent = key
    return i
  }

  static func clip(_ s: String, to n: Int = 64) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

  // Crew's window in front, opened again if the user closed it; back in the Dock with it.
  static func front() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    if let w = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) { w.makeKeyAndOrderFront(nil) } else { reopen?() }
  }

  static func restartEngine() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["kickstart", "-k", "gui/\(getuid())/local.notion-inbox.engine"]
    try? p.run()
  }
}

// A menu line that runs its closure.
final class ClosureItem: NSMenuItem {
  let run: () -> Void
  init(title: String, run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(fire), keyEquivalent: "")
    target = self
  }
  @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
  @objc func fire() { run() }
}

// Gives the menu bar a way to open the window again.
struct MenuBarReopen: View {
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    Color.clear.frame(width: 0, height: 0).onAppear { MenuBar.reopen = { openWindow(id: "main") } }
  }
}
