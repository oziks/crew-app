import AppKit
import Carbon
import InboxCore
import InboxUI
import SwiftUI

// A Spotlight-style panel over the inbox: a global hotkey shows it centered on the screen under the mouse,
// without taking focus away from the app below (non-activating panel); it hides on Esc, on a click elsewhere,
// or once an action hands over to Rex.

let panelSize = CGSize(width: 920, height: 660)
let shadowMargin: CGFloat = 40

final class Panel: NSPanel {
  init() {
    let size = CGSize(width: panelSize.width + shadowMargin * 2, height: panelSize.height + shadowMargin * 2)
    super.init(contentRect: NSRect(origin: .zero, size: size),
               styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isFloatingPanel = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false // drawn by SwiftUI, so it scales and fades with the panel
    hidesOnDeactivate = false
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

struct VisualEffect: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .hudWindow
    v.blendingMode = .behindWindow
    v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Root: View {
  @ObservedObject var model: Model
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    // Light or dark with the system, in the user's Rex themes (Theme.swift).
    PanelView(model: model)
      .frame(width: panelSize.width, height: panelSize.height)
      .background(ZStack { VisualEffect(); Ink.bg })
      .clipShape(shape)
      .overlay(shape.strokeBorder(Color.dyn(0xffffff, 0x000000, 0.11, lightAlpha: 0.12)))
      .shadow(color: .black.opacity(0.45), radius: 34, y: 18)
      // Raycast-like entrance: a short spring from slightly smaller, slightly blurred.
      .scaleEffect(model.shown ? 1 : 0.955, anchor: .top)
      .blur(radius: model.shown ? 0 : 4)
      .opacity(model.shown ? 1 : 0)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// Global hotkey through Carbon: no Accessibility permission needed.
final class HotKey {
  private static var action: (() -> Void)?
  private var ref: EventHotKeyRef?

  // spec: "opt+space", "ctrl+space", "cmd+shift+space", "opt+i"… (letters by their US key position).
  init?(_ spec: String, action: @escaping () -> Void) {
    let keys: [String: UInt32] = [
      "space": 49, "return": 36, "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
      "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
      "j": 38, "k": 40, "n": 45, "m": 46,
    ]
    var mods: UInt32 = 0
    var code: UInt32?
    for part in spec.lowercased().split(separator: "+").map(String.init) {
      switch part {
      case "cmd": mods |= UInt32(cmdKey)
      case "opt", "alt": mods |= UInt32(optionKey)
      case "ctrl": mods |= UInt32(controlKey)
      case "shift": mods |= UInt32(shiftKey)
      default: code = keys[part]
      }
    }
    guard let code else { return nil }
    HotKey.action = action
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
      DispatchQueue.main.async { HotKey.action?() }
      return noErr
    }, 1, &type, nil, nil)
    let id = EventHotKeyID(signature: OSType(0x494E_4258), id: 1) // "INBX"
    guard RegisterEventHotKey(code, mods, id, GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
  }

  static func label(_ spec: String) -> String {
    spec.lowercased().split(separator: "+").map { p -> String in
      switch p {
      case "cmd": return "⌘"
      case "opt", "alt": return "⌥"
      case "ctrl": return "⌃"
      case "shift": return "⇧"
      case "space": return " Space"
      default: return p.uppercased()
      }
    }.joined()
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let model = Model()
  var panel: Panel!
  var hotKey: HotKey?
  var timer: Timer?

  func applicationDidFinishLaunching(_ note: Notification) {
    // --render <png>: the panel on the live inbox, drawn in an offscreen window (light, then -dark), then quit.
    if let i = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(i + 1) {
      let path = CommandLine.arguments[i + 1]
      model.refresh()
      Task { @MainActor in
        for _ in 0..<80 where model.topics.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(1))
        model.laterOpen = CommandLine.arguments.contains("--later")
        for (look, file) in [(NSAppearance.Name.aqua, path), (.darkAqua, path.replacingOccurrences(of: ".png", with: "-dark.png"))] {
          NSAppearance(named: look)!.performAsCurrentDrawingAppearance {
            let r = ImageRenderer(content: LanesStill(model: model).environment(\.colorScheme, look == .darkAqua ? .dark : .light))
            r.scale = 1.5
            if let img = r.cgImage { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file)) }
          }
        }
        exit(0)
      }
      return
    }
    let me = NSRunningApplication.current
    if let id = me.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != me }) {
      NSApp.terminate(nil) // one panel only (launchd may start a second one)
      return
    }
    panel = Panel()
    panel.delegate = self
    panel.contentView = NSHostingView(rootView: LanguageKeyed { Root(model: model) }) // follows the IDE's language
    model.hide = { [weak self] in self?.hide() }
    model.show = { [weak self] in self?.show() }

    // defaults write local.notion-inbox.panel hotkey "ctrl+space" to change it, then relaunch.
    let spec = UserDefaults.standard.string(forKey: "hotkey") ?? "opt+space"
    model.hotkeyLabel = HotKey.label(spec)
    hotKey = HotKey(spec) { [weak self] in self?.toggle() }

    // Every key the panel handles goes through here, before the search field: SwiftUI shortcuts are not reliable in a
    // non-activating panel, and the app has no Edit menu to carry ⌘A/⌘C/⌘V.
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self, e.window === self.panel else { return e }
      return self.handle(e) ? nil : e
    }

    model.refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.panel.isVisible else { return }
        self.model.refresh()
      }
    }
    Appearance.follow() // the look set in the IDE's settings
    if hotKey == nil {
      show()
      model.flash(tr("Raccourci « %@ » indisponible : defaults write local.notion-inbox.panel hotkey …", spec))
    } else if CommandLine.arguments.contains("--show") {
      // --show [--query TEXT] [--dark|--light] [--menu]: open at launch, to look at it (screenshots) without pressing
      // the hotkey or changing the system appearance.
      let args = CommandLine.arguments
      if let i = args.firstIndex(of: "--query"), args.indices.contains(i + 1) { model.query = args[i + 1] }
      if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
      if args.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
      show()
      if args.contains("--menu") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.model.toggleMenu() } }
      if CommandLine.arguments.contains("--selftest") { SelfTest.run(model, panel) }
    }
  }

  func toggle() {
    if panel.isVisible && model.shown { hide() } else { show() }
  }

  func show() {
    AppLanguage.shared.reload() // the language set in the IDE, had its broadcast been missed
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    if let f = screen?.visibleFrame {
      let top = f.maxY - f.height * 0.18 + shadowMargin
      panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: top - panel.frame.height))
    }
    model.menuOpen = false
    model.refresh()
    model.shown = false
    panel.makeKeyAndOrderFront(nil)
    model.focusToken += 1
    DispatchQueue.main.async {
      withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) { self.model.shown = true }
    }
  }

  func hide() {
    guard panel.isVisible else { return }
    withAnimation(.easeIn(duration: 0.1)) { model.shown = false }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
      guard let self, !self.model.shown else { return }
      self.panel.orderOut(nil)
    }
  }

  func windowDidResignKey(_ note: Notification) { hide() }

  private func edit(_ action: String) {
    NSApp.sendAction(Selector((action)), to: nil, from: nil)
  }

  /// true when the panel used the key.
  private func handle(_ e: NSEvent) -> Bool {
    let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
    let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if mods.isEmpty {
      switch e.keyCode {
      case 126: model.move(-1)
      case 125: model.move(1)
      case 36, 76:
        guard e.characters?.isEmpty == false else { return false }
        if model.presetsOpen { model.accept() } else { model.submit() }
      case 48: // ⇥ completes the highlighted suggestion, or offers the combinations on an empty search
        if model.suggesting { model.accept() } else if model.query.isEmpty && !model.menuOpen { model.openPresets() }
      case 53: model.escape()
      default: return false
      }
      return true
    }
    if mods == .command {
      // ⌘1…⌘5 by key position, so they work on AZERTY too.
      if let i = [18, 19, 20, 21, 23].firstIndex(of: Int(e.keyCode)) {
        withAnimation(.snappy(duration: 0.2)) { model.tab = Tab.allCases[i] }
        return true
      }
      switch ch {
      case "a": edit("selectAll:")
      case "c": edit("copy:")
      case "v": edit("paste:")
      case "x": edit("cut:")
      case "z": edit("undo:")
      case "k": model.toggleMenu()
      case "n": model.newTicket()
      case "f", "o", "r", "e", "t", "d", "i": model.perform(key: "⌘" + ch.uppercased())
      default:
        // ⌘⌫ ignores the ticket only with nothing typed: while typing it keeps erasing the line.
        guard e.keyCode == 51, model.query.isEmpty, !model.menuOpen else { return false }
        model.perform(key: "⌘⌫")
      }
      return true
    }
    if mods == [.command, .shift] {
      switch ch {
      case "z": edit("redo:")
      case "f": model.perform(key: "⇧⌘F")
      case "a": model.perform(key: "⇧⌘A")
      case "n": model.perform(key: "⇧⌘N")
      case "r": model.perform(key: "⇧⌘R")
      case "l": model.perform(key: "⇧⌘L")
      case "d": model.pilot()
      default: return false
      }
      return true
    }
    return false
  }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

// The list column as --render draws it: the lanes laid out whole (ImageRenderer leaves a ScrollView empty).
struct LanesStill: View {
  @ObservedObject var model: Model
  @Namespace private var ns
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(model.sections) { sec in
        HStack(spacing: 8) {
          Text(sec.label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
          Text(verbatim: "\(sec.items.count)").font(.mono(11, .medium)).foregroundStyle(Ink.faint)
          if sec.folded { Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.faint) }
          Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
        ForEach(sec.folded ? [] : sec.items) { t in
          TopicRow(topic: t, selected: t.id == model.selected?.id, line: model.line(t), ns: ns)
        }
      }
    }
    .padding(8).frame(width: 404).background(Ink.side)
  }
}
