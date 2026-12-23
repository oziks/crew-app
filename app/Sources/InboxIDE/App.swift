import AppKit
import InboxUI
import InboxCore
import SwiftUI

// The IDE: a regular window (Dock, ⌘Tab, full screen), next to the ⌥Space panel kept for quick looks.
// --light / --dark force a look (screenshots); otherwise it follows the system.
@main
struct InboxIDEApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var model = IDEModel()

  init() {
    NSApplication.shared.setActivationPolicy(.regular)
    let args = CommandLine.arguments
    // After launch: set during init, it kept SwiftUI from opening any window (macOS 26).
    DispatchQueue.main.async {
      Appearance.follow()
      if args.contains("--light") { NSApplication.shared.appearance = NSAppearance(named: .aqua) }
      if args.contains("--dark") { NSApplication.shared.appearance = NSAppearance(named: .darkAqua) }
    }
    if let i = args.firstIndex(of: "--render-sample"), args.indices.contains(i + 1) { Sample.render(to: args[i + 1]) }
    if let i = args.firstIndex(of: "--render-network"), args.indices.contains(i + 1) {
      let dir = args[i + 1]
      DispatchQueue.main.async { MainActor.assumeIsolated { NetworkRender.run(to: dir) } }
    }
    if let i = args.firstIndex(of: "--render-last-said"), args.indices.contains(i + 1) { BoardRender.lastSaid(to: args[i + 1]) }
    if let i = args.firstIndex(of: "--render-history"), args.indices.contains(i + 2), let id = Int(args[i + 1]) { BoardRender.history(id, to: args[i + 2]) }
    if let i = args.firstIndex(of: "--render-board"), args.indices.contains(i + 1) {
      let path = args[i + 1]
      DispatchQueue.main.async { MainActor.assumeIsolated { BoardRender.run(to: path) } }
    }
    if args.contains("--render-network-day") {
      DispatchQueue.main.async { MainActor.assumeIsolated { NetworkDayRender.run(args) } }
    }
  }

  var body: some Scene {
    Window("Crew", id: "main") {
      LanguageKeyed { IDE2View(model: model) } // the settings' language, applied at once
        .frame(minWidth: 1100, minHeight: 680)
        .onOpenURL { model.handle(url: $0) }
        .background(MenuBarReopen())
        .onAppear {
          model.boot()
          // Crew in the menu bar, once; never for a self-test or a demo (the real one may run beside them).
          if MenuBar.shared == nil, !CommandLine.arguments.contains("--selftest"), Demo.scene == nil {
            MenuBar.shared = MenuBar(model: model)
            // UserNotifications needs an app bundle: a bare binary (a render, swift run) would crash on it.
            if Bundle.main.bundleIdentifier != nil, !CommandLine.arguments.contains(where: { $0.hasPrefix("--render") }) {
              Notifier.shared = Notifier(model: model)
            }
          }
          if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
            let topic = CommandLine.arguments.indices.contains(i + 1) ? Int(CommandLine.arguments[i + 1]) ?? 0 : 0
            SelfTest.run(model, topic: topic)
          }
          if let scene = Demo.scene { Demo.run(model, scene: scene) }
          NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1440, height: 900)
    // Always opens at launch: a window closed in the last session was restored as closed, and nothing showed.
    .defaultLaunchBehavior(.presented)
    .restorationBehavior(.disabled)
    .commands {
      // ⌘, opens the settings' tab, Crew's own page: no Settings window beside it.
      CommandGroup(replacing: .appSettings) {
        Button(tr("Réglages…")) { model.openSettings() }.keyboardShortcut(",", modifiers: .command)
      }
      CommandGroup(replacing: .newItem) {} // no File menu: its Close would take ⌘W from "Fermer l’onglet" (⌘N is a key)
      CommandMenu("Agent") {
        Button(tr("Arrêter l’agent")) { if let id = model.visibleAgent { model.kill(id) } }.keyboardShortcut(".", modifiers: .command)
        Button(tr("Fermer l’onglet")) {
          model.closePage(model.page)
        }.keyboardShortcut("w", modifiers: .command)
        Button(tr("Fermer les autres onglets")) { if let id = model.shownTab { model.closeOthers(id) } }.keyboardShortcut("w", modifiers: [.command, .option])
      }
      // The ticket's actions: the shared list (the panel shows the same), with its keys. ↵ and ⌘⌫ go through the key
      // monitor (they must not fire while typing).
      CommandMenu("Ticket") {
        Button(tr("Rechercher…")) { model.togglePalette() }.keyboardShortcut("k", modifiers: .command)
        Divider()
        ForEach(model.topicActions) { a in
          if let (key, mods) = Shortcut.parse(a.key) {
            Button(a.label) { model.perform(a) }.keyboardShortcut(key, modifiers: mods)
          } else {
            Button(a.label + (a.key.isEmpty ? "" : "  " + a.key)) { model.perform(a) }
          }
        }
        Divider()
        Button(tr("Rafraîchir l’inbox")) { Task { await model.refreshFeed() } }.keyboardShortcut("r", modifiers: [.command, .option])
      }
    }
  }
}

// Closing the window keeps Crew running in the menu bar (MenuBar); ⌘Q quits. Opened again from the Finder or
// Spotlight, its window comes back.
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows { MenuBar.front() }
    return true
  }
}

// "⇧⌘F" → f with ⌘⇧, for a menu item. nil for ↵ and ⌘⌫, which the key monitor handles.
enum Shortcut {
  static func parse(_ s: String) -> (KeyEquivalent, EventModifiers)? {
    var mods: EventModifiers = []
    var rest = Substring(s)
    while let c = rest.first, "⌘⇧⌥⌃".contains(c) {
      mods.insert(c == "⌘" ? .command : c == "⇧" ? .shift : c == "⌥" ? .option : .control)
      rest = rest.dropFirst()
    }
    guard !mods.isEmpty, rest.count == 1, let c = rest.first, c.isLetter || c.isNumber else { return nil }
    return (KeyEquivalent(Character(c.lowercased())), mods)
  }
}

// --render-sample <png>: a message with code, rendered offscreen, to check the markdown and the highlighting.
@MainActor
enum Sample {
  static let text = """
  ## Diagnostic
  Le bug vient de `add()` dans **math.mjs** : un mauvais opérateur. Il est réel et reproductible depuis le [ticket](https://notion.so).

  1. Le test échoue avant la correction.
  2. Il passe après, sans toucher `mul()`.

  - **Fait** : ticket lu, bug confirmé à `math.mjs:1`.
  - **En cours** : rien.
    - détail imbriqué
  - **Suite** : je lance la correction ?

  > Point de vigilance : la page Notion n'existe pas, les écritures échoueront.

  | Fichier | Avant | Après |
  |---|---|---|
  | math.mjs | a - b | a + b |
  | math.test.mjs | absent | 3 cas |

  ```ts
  // Sums its operands.
  export const add = (a: number, b: number): number => a + b;
  const total = [1, 2, 3].reduce(add, 0); // 6
  ```

  ```bash
  git log --oneline -3 $BRANCH | grep "fix" # recent fixes
  ```

  ```diff
  --- a/math.mjs
  -export const add = (a, b) => a - b;
  +export const add = (a, b) => a + b;
  ```

  ```json
  {"id": 147, "state": "triaged", "unread": true}
  ```
  """

  static func render(to path: String) {
    let view = MarkdownView(text).padding(24).frame(width: 760).background(Ink.bg).foregroundStyle(Ink.text)
      .environment(\.codeScrolls, false)
    (NSApplication.shared.appearance ?? NSAppearance(named: .aqua)!).performAsCurrentDrawingAppearance {
      let r = ImageRenderer(content: view)
      r.scale = 2
      if let img = r.cgImage {
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
      }
    }
    exit(0)
  }
}

// --render-board <png>: À moi and the board's rail (direction B) on the live inbox and engine, drawn offscreen in the
// light then the dark look (<png> and <png>-dark.png), to check the board without a screen.
@MainActor
enum BoardRender {
  // --render-history <ticket> <png>: a ticket's history with its notifications' marks, on the live inbox.
  static func history(_ id: Int, to path: String) {
    Task { @MainActor in
      let model = IDEModel()
      await model.refreshFeed(); await model.refreshAgents(); await model.loadNotices(id)
      guard let t = model.topics.first(where: { $0.id == id }) else { exit(1) }
      let notion = Activity.of(t, agents: false)
      let placed = Notice.place(model.notices[id] ?? [], in: notion)
      let history = (notion + placed.own.map { n in
        Activity(id: "n\(n.id)", date: n.date, kind: "notification",
                 headline: n.agentId.flatMap { a in model.agent(a).map { tr("Notifié · %@", model.title($0)) } } ?? tr("Notifié"),
                 body: n.said(on: id))
      }).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(8)
      for (look, file) in [(NSAppearance.Name.aqua, path), (.darkAqua, path.replacingOccurrences(of: ".png", with: "-dark.png"))] {
        let view = VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(history.enumerated()), id: \.element.id) { i, a in
            let own = placed.own.first { "n\($0.id)" == a.id }
            ActivityRow(item: a, last: i == history.count - 1, marks: own.map { [$0] } ?? placed.under[a.id] ?? []) {}
          }
        }.padding(32).frame(width: 640).background(Ink.bg)
        NSAppearance(named: look)!.performAsCurrentDrawingAppearance {
          let r = ImageRenderer(content: view.environment(\.colorScheme, look == .darkAqua ? .dark : .light))
          r.scale = 1.5
          if let img = r.cgImage { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file)) }
        }
      }
      exit(0)
    }
  }
  // --render-last-said <png>: the pinned last message above a conversation, light and dark.
  static func lastSaid(to path: String) {
    Task { @MainActor in
      let model = IDEModel()
      let items: [TranscriptItem] = [
        .text(seq: 2, text: "J’ai regardé le flux des notifications : le poller et les rappels passent par `osascript`, Crew n’a rien en propre."),
        .tool(seq: 3, id: "a", name: "Bash", summary: "git worktree add -q ../notion-inbox-fold -b feat/fold-commands master", state: .ok, output: ""),
        .tool(seq: 5, id: "b", name: "Read", summary: "app/Sources/InboxCore/Engine.swift", state: .ok, output: ""),
        .tool(seq: 6, id: "c", name: "Bash", summary: "swift run -q checks 2>&1 | grep -E \"FAIL|fold\"", state: .ok, output: "ok   commands between two messages fold"),
        .tool(seq: 7, id: "d", name: "Bash", summary: "npm test", state: .failed, output: "# fail 1\nnot ok 12 - reminders: prod group"),
        .tool(seq: 8, id: "e", name: "Bash", summary: "npm test -- engine/reminders.test.mjs", state: .ok, output: "# pass 12"),
        .text(seq: 9, text: "Les 242 tests passent. Je branche la notif de Crew et le journal côté moteur."),
      ]
      let said = "aussi ce qui serait génial dans les vues prompt, que mon dernier message soit glué dans le header, et que je puisse cliquer dessus pour revenir le plus facilement dessus"
      for (look, file) in [(NSAppearance.Name.aqua, path), (.darkAqua, path.replacingOccurrences(of: ".png", with: "-dark.png"))] {
        let view = VStack(spacing: 0) {
          LastSaid(text: said) {}
          VStack(alignment: .leading, spacing: 14) {
            ForEach(TranscriptItem.blocks(items)) { b in
              switch b {
              case .item(let i): ItemView(model: model, agentId: 0, item: i)
              case .tools(let t): ToolGroup(tools: t, root: nil)
              }
            }
          }.frame(maxWidth: IDEModel.measure).padding(24).frame(maxWidth: .infinity)
          Spacer()
        }.frame(width: 900, height: 420).background(Ink.bg)
        NSAppearance(named: look)!.performAsCurrentDrawingAppearance {
          let r = ImageRenderer(content: view.environment(\.colorScheme, look == .darkAqua ? .dark : .light).environment(\.drawnStill, true))
          r.scale = 1.5
          if let img = r.cgImage { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file)) }
        }
      }
      exit(0)
    }
  }
  static func run(to path: String) {
    let model = IDEModel()
    Task { @MainActor in
      await model.refreshFeed()
      await model.refreshAgents()
      model.scope = ProcessInfo.processInfo.environment["RENDER_SCOPE"].flatMap(Scope.init(rawValue:)) ?? .waiting // RENDER_SCOPE=new: Non lus
      for (look, file) in [(NSAppearance.Name.aqua, path), (.darkAqua, path.replacingOccurrences(of: ".png", with: "-dark.png"))] {
        let view = HStack(spacing: 0) { Rail(model: model).frame(maxHeight: .infinity, alignment: .top).background(Ink.side); SpacePage(model: model) }
          .frame(width: 1380, height: 820).background(Ink.bg)
        NSAppearance(named: look)!.performAsCurrentDrawingAppearance {
          let r = ImageRenderer(content: view.environment(\.colorScheme, look == .darkAqua ? .dark : .light).environment(\.drawnStill, true))
          r.scale = 1.5
          if let img = r.cgImage { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file)) }
        }
      }
      exit(0)
    }
  }
}
