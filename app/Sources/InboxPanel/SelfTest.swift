import AppKit

// `InboxPanel --selftest`: drives the shown panel with key events posted to its own queue (never to other apps),
// through the same path as real keys (key monitor, then search field), prints one line per check, then quits
// with status 1 when one failed. The pasteboard is put back as it was.
@MainActor
enum SelfTest {
  static func run(_ model: Model, _ panel: NSPanel) {
    Task { @MainActor in
      let pb = NSPasteboard.general
      let saved = pb.string(forType: .string)
      var failed = false
      @MainActor func check(_ name: String, _ ok: Bool, _ got: Any) {
        print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : " (got \(got))")")
        if !ok { failed = true }
      }
      @MainActor func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) async {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: 0,
                                   windowNumber: panel.windowNumber, context: nil, characters: chars,
                                   charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
          NSApp.postEvent(e, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(120))
      }

      for _ in 0..<50 where model.topics.isEmpty { try? await Task.sleep(for: .milliseconds(100)) } // feed loaded
      try? await Task.sleep(for: .seconds(0.5)) // field focused
      // PANEL_SHOTS=<dir> [PANEL_TOPICS=146,145]: the panel drawn on those tickets, light then dark, then quit.
      if let dir = ProcessInfo.processInfo.environment["PANEL_SHOTS"] {
        let ids = (ProcessInfo.processInfo.environment["PANEL_TOPICS"] ?? "").split(separator: ",").compactMap { Int($0) }
        for look in ["light", "dark"] {
          NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
          for id in ids.isEmpty ? [model.selected?.id].compactMap({ $0 }) : ids {
            model.select(id)
            try? await Task.sleep(for: .seconds(2.5)) // the summary
            if let v = panel.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
              v.cacheDisplay(in: v.bounds, to: rep)
              try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/panel-\(id)-\(look).png"))
            }
          }
        }
        exit(0)
      }
      check("feed loaded", !model.topics.isEmpty, model.loadError ?? "empty")
      for c in "23614" { await key(String(c), 18) }
      check("typing fills the search", model.query == "23614", model.query)
      await key("a", 12, .command)
      await key("c", 8, .command)
      check("⌘A ⌘C copies the search", pb.string(forType: .string) == "23614", pb.string(forType: .string) ?? "nil")
      pb.clearContents(); pb.setString("pasted", forType: .string)
      await key("a", 12, .command)
      await key("v", 9, .command)
      check("⌘A ⌘V replaces the search", model.query == "pasted", model.query)
      await key("z", 6, .command)
      check("⌘Z undoes the paste", model.query == "23614", model.query)
      await key("\u{1b}", 53)
      check("Esc clears the search", model.query.isEmpty, model.query)
      let first = model.selected?.id
      await key("\u{f701}", 125)
      check("↓ moves the selection", model.selected?.id != first, String(describing: model.selected?.id))
      await key("k", 40, .command)
      check("⌘K opens the actions", model.menuOpen, model.menuOpen)
      await key("\u{1b}", 53)
      check("Esc closes them", !model.menuOpen, model.menuOpen)
      await key("&", 18, .command)
      await key("é", 19, .command)
      check("⌘2 (AZERTY) shows À toi", model.tab == .you, model.tab)
      await key("&", 18, .command)
      for c in "agent:w" { await key(String(c), 0) }
      await key("\t", 48)
      check("⇥ completes a filter", model.query == "agent:waiting ", model.query)
      await key("\u{1b}", 53)
      await key("\u{1b}", 53)
      check("Esc then Esc clears it", model.query.isEmpty, model.query)
      await key("\t", 48)
      check("⇥ on an empty search offers combinations", model.presetsOpen && model.suggesting, model.presetsOpen)
      await key("\r", 36)
      check("↵ takes the first one", model.query == "agent:blocked ", model.query)
      await key("\u{1b}", 53)

      pb.clearContents()
      if let saved { pb.setString(saved, forType: .string) }
      exit(failed ? 1 : 0)
    }
  }
}
