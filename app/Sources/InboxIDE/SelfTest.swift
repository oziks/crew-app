import InboxCore
import AppKit
import SwiftUI

// `InboxIDE --selftest` (on a test engine and inbox: ENGINE_CONFIG, NOTION_INBOX_DB): drives the window with key events
// posted to its own queue (never to other apps), prints one line per check, then quits with status 1 when one failed.
// Sending is stubbed: no message reaches the engine.
@MainActor
enum SelfTest {
  static func run(_ model: IDEModel, topic: Int) {
    // The window's tabs from an earlier run (the selftest's own defaults, never Crew's): T'attend alone.
    model.pages = [.space(.waiting)]; model.origins = [:]; model.spaces = [:]
    Page.save(model.pages); Page.saveOrigins([:])
    model.go(.space(.waiting))
    setvbuf(stdout, nil, _IOLBF, 0) // lines out as they come, even if the run is cut short
    Task { @MainActor in
      var failed = false
      var sent: (Int, String)?
      model.sendHook = { id in sent = (id, model.drafts[id] ?? "") }
      @MainActor func check(_ name: String, _ ok: Bool, _ got: Any) {
        print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : " (got \(got))")")
        if !ok { failed = true }
      }
      @MainActor func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 900 } }
      @MainActor func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) async {
        guard let w = window() else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: 0,
                                   windowNumber: w.windowNumber, context: nil, characters: chars,
                                   charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
          NSApp.postEvent(e, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(150))
      }
      @MainActor func type(_ s: String) async { for c in s { await key(String(c), 0) } }
      // IDE_SHOTS=<dir>: the live window drawn to <dir>/<name>.png at that step, to look at the result.
      @MainActor func snap(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["IDE_SHOTS"], let v = window()?.contentView?.superview,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
      }

      for _ in 0..<80 where model.topics.isEmpty || model.agents.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
      // SHOT_PLAN="ticket:120,agent:25,palette:25,…": each screen drawn to IDE_SHOTS/<n>-<step>-<light|dark>.png,
      // in the light look then the dark one, and quit. For design reviews on real data.
      if let plan = ProcessInfo.processInfo.environment["SHOT_PLAN"] {
        let steps = plan.split(separator: ",").map { $0.split(separator: ":").map(String.init) }
        for look in ["light", "dark"] {
          NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
          for (n, step) in steps.enumerated() {
            let arg = step.count > 1 ? Int(step[1]) ?? 0 : 0
            model.paletteOpen = false
            model.expandedCard = nil; model.focusedCard = [:]
            model.pilotDraft = nil
            model.ticketDraft = nil
            model.viewer = nil
            switch step[0] {
            case "newticket": // arg 1: a pasted text, cut into tickets
              model.openNewTicket()
              model.ticketDraft?.text = arg == 1
                ? "Sacha, retours de la démo :\n- le sélecteur de record ne propose que les variables\n- l’icône LinkedIn est bleue au lieu de grise\n- export CSV : les accents disparaissent"
                : "Export CSV coupe les accents"
            case "scope": // Inbox IDE 2: the rail's scope, by its place (0 T'attend … 6 Brouillons)
              model.setScope(Scope.allCases[min(arg, Scope.allCases.count - 1)])
            case "page": // Inbox IDE 2: a ticket in its tab
              if let t = model.topics.first(where: { $0.id == arg }) { model.open(page: .ticket(t.id)) }
            case "ticketpage": // a ticket in its tab, its own "Ticket" sub-tab in front (no agent's dock)
              if let t = model.topics.first(where: { $0.id == arg }) { model.open(page: .ticket(t.id)); model.showTicket() }
            case "viewer": // a ticket's screenshot viewer, on its nth screenshot (viewer:147:2), from its Ticket sub-tab
              if let t = model.topics.first(where: { $0.id == arg }) {
                model.open(page: .ticket(t.id)); model.showTicket()
                await model.loadShots(t.id)
                let list = model.shots[t.id] ?? []
                let n = step.count > 2 ? Int(step[2]) ?? 0 : 0
                if list.indices.contains(n) { model.openViewer(topic: t.id, id: list[n].id) }
              }
            case "slide": // an agent's tab, its ticket's side slide scrolled to its nth screenshot (slide:44:2)
              if let t = model.agent(arg)?.topicId {
                model.open(page: .ticket(t)); model.show(arg)
                await model.loadShots(t)
                let list = model.shots[t] ?? []
                let n = step.count > 2 ? Int(step[2]) ?? 0 : 0
                try? await Task.sleep(for: .milliseconds(500))
                if list.indices.contains(n) { withAnimation { model.slide[t] = list[n].id } }
              }
            case "inline": // an agent's tab, then a click on its newest inline screenshot: the shared viewer on it
              if let t = model.agent(arg)?.topicId {
                model.open(page: .ticket(t)); model.show(arg)
                await model.loadShots(t)
                if let s = model.shots[t]?.first(where: { $0.agentId == arg }) {
                  try? await Task.sleep(for: .milliseconds(500))
                  model.openViewer(agent: arg, path: s.path)
                }
              }
            case "jump": // « Voir dans l'échange » on a ticket's nth screenshot (jump:147:2): its agent's tab at that moment
              if let t = model.topics.first(where: { $0.id == arg }) {
                await model.loadShots(t.id)
                let list = model.shots[t.id] ?? []
                let n = step.count > 2 ? Int(step[2]) ?? 0 : 0
                if list.indices.contains(n) { model.showInTranscript(list[n]); try? await Task.sleep(for: .milliseconds(400)) }
              }
            case "agent": // an agent's conversation, in its ticket's tab
              if let t = model.agent(arg)?.topicId { model.open(page: .ticket(t)); model.show(arg) }
            case "card": // an agent's second open card brought to the front of its dock and read in full there
              if let a = model.agent(arg), let t = a.topicId {
                model.open(page: .ticket(t)); model.show(arg)
                await model.open(arg)
                let cards = model.waiting(arg).filter { if case .card = $0.body { return true }; return false }
                if let c = cards.dropFirst().first ?? cards.first { model.openProposal(agent: arg, id: c.id) }
              }
            case "pilotpage": // Inbox IDE 2: the first pilot in its tab, then the nth ticket of its queue beside it
              if let p = model.pilots.first?.id {
                model.open(page: .pilot(p))
                await model.refreshQueue(p)
                if arg > 0, let items = model.queues[p]?.waves.flatMap(\.items), items.indices.contains(arg - 1) { model.openQueued(items[arg - 1]) }
              }
            case "peek": // Inbox IDE 2: the space's table, its nth row beside it
              model.setScope(model.scope)
              if model.flat.indices.contains(arg) { model.select(model.flat[arg].topic); model.peek = true }
            case "tabs": // Inbox IDE 2: every ticket of the inbox in a tab (arg: the one in front), past what the bar holds
              for t in model.topics { model.open(page: .ticket(t.id)) }
              if model.pages.indices.contains(arg) { model.go(model.pages[arg]) }
              if let w = window() { var f = w.frame; f.size.width = 1100; w.setFrame(f, display: true) } // a narrow window
            case "remind": // the reminder line on the ticket in front: 0 empty, 1 "en prod : …", 2 "demain 14h …"
              if let t = model.topic {
                model.remindDraft = .init(topic: t.id, line: ["", "en prod : lancer le backfill", "demain 14h relancer Sacha"][min(arg, 2)])
              }
            case "prepare": // a free agent on the ticket in front, its worktree still being made, a message written
              let before = Set(model.agents.map(\.id))
              model.start("chat")
              for _ in 0..<40 where model.agents.allSatisfy({ before.contains($0.id) }) { try? await Task.sleep(for: .milliseconds(50)) }
              if let a = model.agents.first(where: { !before.contains($0.id) }) { model.drafts[a.id] = "Explique-moi pourquoi l’export perd les colonnes" }
              try? await Task.sleep(for: .milliseconds(400))
            case "conv": // a conversation with Crew, by its agent id (an archived one: its list unfolded)
              model.openConversation(arg)
              try? await Task.sleep(for: .milliseconds(1200))
            case "newconv": // ⇧⌘J: a fresh conversation
              model.newAssistant()
              try? await Task.sleep(for: .milliseconds(1500))
            case "rename": // a conversation, its name being edited in the list
              model.openConversation(arg)
              try? await Task.sleep(for: .milliseconds(800))
              model.renaming = arg
            case "assistant": // the conversation the user last used, as ⌘J opens it
              model.openAssistant()
              try? await Task.sleep(for: .milliseconds(1200))
            case "network": // the Network view on its demo, arg seconds into it (a picture at each step: network:4,network:9)
              if !model.onNetwork { model.networkDemo = true; model.openNetwork() }
              try? await Task.sleep(for: .seconds(Double(max(arg, 1))))
            case "settings": // ⌘,: the settings' tab; arg 1: a value edited in place, 2: the test browser's sites, 3: back to Général, 4: the Notion statuses, 5: the models, 6: the storage, 7: GitHub
              model.settingsEdit = nil
              model.openSettings()
              if arg == 1 { try? await Task.sleep(for: .milliseconds(800)); model.settingsEdit = "prod.from" }
              if arg == 2 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "Navigateur de test" }
              if arg == 3 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "Général" }
              if arg == 5 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "Modèles" }
              if arg == 4 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "Statuts Notion" }
              if arg == 6 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "Stockage" }
              if arg == 7 { try? await Task.sleep(for: .milliseconds(800)); model.settingsAnchor = "GitHub" }
            case "launch": // the context sheet before an analyse (0) or a fix (1), on the ticket in front
              if let t = model.topic { model.launchDraft = .init(topic: t.id, kind: arg == 1 ? "fix" : "analyse", text: model.notes[t.id] ?? "") }
            case "pilot":
              model.selectPilot(arg)
            case "dépiler", "depiler":
              model.query = "is:open"; model.openPilotSheet()
              model.pilotDraft?.text = "Corrige si c’est simple, sinon explique-moi pourquoi. Une PR par ticket."
            case "ticket":
              if let t = model.topics.first(where: { $0.id == arg }) { model.select(t); model.showTicket() }
            case "agent":
              await model.open(arg)
            case "palette": // an agent's tab then ⌘K; a word instead of a number: ⌘K with that query (palette:add)
              if step.count > 1, Int(step[1]) == nil { model.togglePalette(); model.paletteQuery = step[1]; model.paletteQueryChanged() }
              else { if arg > 0 { await model.open(arg) }; model.togglePalette() }
            default: break
            }
            try? await Task.sleep(for: .seconds(step[0] == "ticket" ? 4 : 1.5)) // the summary may need the engine
            snap("\(n)-\(step.joined(separator: "_"))-\(look)")
          }
        }
        exit(0)
      }
      // Each flow of the rail, with real keys. Two open tickets made unread first (an earlier run read them), for the
      // table's keys on the Non lus view.
      if let db = ProcessInfo.processInfo.environment["NOTION_INBOX_DB"] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db, "UPDATE topics SET event_at = strftime('%Y-%m-%dT%H:%M:%fZ'), seen_at = NULL WHERE id IN (SELECT id FROM topics WHERE state = 'triaged' AND id NOT IN (SELECT topic_id FROM reminders) ORDER BY id DESC LIMIT 2)"]
        try? p.run(); p.waitUntilExit()
        await model.refreshFeed()
      }
      try? await Task.sleep(for: .seconds(1))
      await key("g", 5); await key("e", 14)
      check("G E: Tickets, En cours, in its tab, a row under the cursor", model.scope == .doing && model.page == .space(.new)
        && model.pages == [.space(.waiting), .space(.new)]
        && (model.flat.isEmpty || model.flat.contains { $0.topic.id == model.selectedTopic }), (model.scope, model.selectedTopic as Any))
      await key("g", 5); await key("n", 45)
      let rows = model.flat.map(\.topic.id)
      // The ticket under the cursor stays when the view holds it, else its first row comes.
      check("G N: the Non lus view, a row of it under the cursor", model.scope == .new && model.selectedTopic.map { rows.contains($0) } == true, (model.scope, rows, model.selectedTopic as Any))
      check("the test inbox has two unread tickets for the table's keys", rows.count > 1, rows)
      if rows.count > 1 {
        // From the first row, whatever row G N kept: J then has a row to go to.
        if let first = model.flat.first?.topic { model.select(first) }
        await key("j", 38)
        check("J moves the cursor, no tab opens", model.selectedTopic == rows[1] && model.page == .space(.new) && model.pages.count == 2, (model.selectedTopic as Any, model.pages))
        await key(" ", 49)
        check("Espace shows the row beside the table", model.peek, model.peek)
        await key("\r", 36)
        check("↵ opens it in a tab, right after Tickets", model.page == .ticket(rows[1]) && model.pages == [.space(.waiting), .space(.new), .ticket(rows[1])] && !model.peek, (model.page, model.pages))
        await key("\u{1b}", 53)
        check("Esc goes back to the table, the tab stays", model.page == .space(.new) && model.pages.count == 3 && model.selectedTopic == rows[1], (model.page, model.pages))
      }
      await key("g", 5); await key("\u{1b}", 53)
      check("Esc cancels a pending G", !model.gPending && model.scope == .new, model.gPending)
      // Tabs past the bar's room: the first ones, the one in front always among them, the rest behind ⌄.
      do {
        let ps = (1...12).map { Page.ticket($0) }
        let a = Page.fitting(ps, front: .ticket(2), slots: 5), b = Page.fitting(ps, front: .ticket(10), slots: 5)
        check("tabs that fit all show, no chevron", Page.fitting(ps, front: nil, slots: 12).hidden.isEmpty, "")
        check("past the room, the first tabs show and the rest hide", a.shown == Array(ps.prefix(5)) && a.hidden.count == 7, a)
        check("the tab in front is never hidden", b.shown.contains(.ticket(10)) && b.shown.count == 5 && !b.hidden.contains(.ticket(10)), b)
      }
      // ⇧⌘L: the reminder line; nothing understood keeps it open, Esc closes it.
      if model.topic.map({ !$0.closed }) == true {
        await key("l", 37, [.command, .shift])
        check("⇧⌘L opens the reminder line", model.remindDraft != nil, model.remindDraft as Any)
        model.remindDraft?.line = "lancer le backfill"
        await key("\r", 36)
        check("↵ without a when keeps it open", model.remindDraft != nil, model.remindDraft as Any)
        model.remindDraft?.line = "demain 14h lancer le backfill"
        check("it reads the when", model.remindDraft?.parsed?.kind == "date" && model.remindDraft?.parsed?.text == "Lancer le backfill", model.remindDraft?.parsed as Any)
        await key("\u{1b}", 53)
        check("Esc closes it", model.remindDraft == nil, "")
      }
      // An analyse asks for the user's context first; Esc leaves without starting anything.
      if let t = model.topic {
        let agents = model.agents.count
        model.start("analyse")
        for _ in 0..<30 where model.launchDraft == nil { try? await Task.sleep(for: .milliseconds(100)) }
        check("an analyse opens the context sheet first", model.launchDraft?.topic == t.id && model.launchDraft?.kind == "analyse", model.launchDraft as Any)
        await key("\u{1b}", 53)
        check("Esc closes it, nothing started", model.launchDraft == nil && model.agents.count == agents, model.agents.count)
      }
      // A free agent's tab opens at once, while its worktree is made (a test engine with ENGINE_WORKTREE_DELAY_MS
      // shows it); a message is held in the field until it is ready. Stopped after, nothing sent.
      if let t = model.topic {
        let before = Set(model.agents.map(\.id))
        let clock = ContinuousClock.now
        model.start("chat")
        for _ in 0..<40 where model.agents.allSatisfy({ before.contains($0.id) }) { try? await Task.sleep(for: .milliseconds(50)) }
        let opened = ContinuousClock.now - clock
        if let a = model.agents.first(where: { !before.contains($0.id) }) {
          check("a free agent's tab opens at once, before its worktree", opened < .seconds(1.5) && a.topicId == t.id, "\(opened) \(a.status)")
          if a.status == "preparing" {
            model.drafts[a.id] = "explique-moi le ticket"
            model.send(a.id)
            check("a message written while it prepares stays in the field", model.drafts[a.id] == "explique-moi le ticket", model.drafts[a.id] as Any)
            for _ in 0..<100 where model.agent(a.id)?.status == "preparing" { try? await Task.sleep(for: .milliseconds(100)) }
            check("then it waits for the user", model.agent(a.id)?.status == "input", model.agent(a.id)?.status as Any)
          }
          model.drafts[a.id] = nil
          model.kill(a.id)
          try? await Task.sleep(for: .milliseconds(300))
        } else { check("a free agent's tab opens at once, before its worktree", false, opened) }
      }
      // ⌘J: the conversation the user last used, no tab; a card it proposes changes nothing before ⌘↵, then
      // its actions run and it is marked applied. The card is written in the test inbox (no model runs here).
      do {
        let saved = (model.pages, model.page)
        // The Crew pill, right after the traffic lights: a real click opens the assistant, which takes no tab.
        if let w = window(), let content = w.contentView {
          let at = NSPoint(x: 84 + 30, y: content.frame.height - Bar2.lights)
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
              NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(60))
          }
          for _ in 0..<60 where !model.onAssistant { try? await Task.sleep(for: .milliseconds(50)) }
          check("a click on the Crew pill opens the assistant", model.onAssistant, model.page)
          check("the assistant has no tab in the row", model.onAssistant && !model.tabPages.contains(model.page) && model.pages == saved.0, (model.page, model.pages))
          snap("crew-pill")
          model.go(saved.1)
          check("leaving it, the tab it was opened over is in front again", !model.onAssistant && model.page == saved.1, model.page)
          window()?.makeFirstResponder(nil)
        }
        await key("j", 38, .command)
        for _ in 0..<40 where !model.onAssistant { try? await Task.sleep(for: .milliseconds(50)) }
        check("⌘J opens the assistant, still no tab", model.onAssistant && !model.tabPages.contains(model.page), model.page)
        if case .pilot(let id) = model.page {
          await key("j", 38, .command)
          try? await Task.sleep(for: .milliseconds(400))
          check("⌘J again stays on the conversation last used", model.page == .pilot(id) && model.assistants.first?.id == id, (model.page, model.assistants.map(\.id)))
          // The ticket left selected behind the assistant is out of reach: ⌘D, ⌘⌫ and ⌘K act on what is on screen.
          if let hidden = model.topic {
            let state = hidden.state
            await key("d", 2, .command)
            window()?.makeFirstResponder(nil)
            await key("\u{8}", 51, .command)
            try? await Task.sleep(for: .milliseconds(600))
            await model.refreshFeed()
            check("on the assistant, ⌘D and ⌘⌫ leave the ticket behind it alone", model.target == nil && model.topicActions.isEmpty
              && model.topics.first { $0.id == hidden.id }?.state == state, (hidden.id, state, model.topics.first { $0.id == hidden.id }?.state as Any))
          } else {
            await key("\u{8}", 51, .command)
          }
          // ⌘⌫ there archived the conversation itself: back from « Archivées » for what follows.
          for _ in 0..<30 where model.agent(id)?.status != "ended" { try? await Task.sleep(for: .milliseconds(100)) }
          check("on the assistant, ⌘⌫ archives the conversation", model.agent(id)?.status == "ended", model.agent(id)?.status as Any)
          model.reopenConversation(id)
          for _ in 0..<40 where model.page != .pilot(id) || model.agent(id)?.status == "ended" { try? await Task.sleep(for: .milliseconds(100)) }
          if let t = model.topics.first(where: { !$0.closed && $0.reminder == nil }), let db = ProcessInfo.processInfo.environment["NOTION_INBOX_DB"] {
            let card = "selftest-\(Int(Date().timeIntervalSince1970))"
            let data = #"{"id":"\#(card)","reason":"Mergé, à vérifier après la mise en prod","actions":[{"topic_id":\#(t.id),"title":"","op":"remind","when":"prod","text":"vérifier le backfill"}]}"#
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            p.arguments = [db, "INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (\(id), (SELECT ifnull(max(seq), 0) + 1 FROM agent_events WHERE agent_id = \(id)), 'proposal', '\(data)', strftime('%Y-%m-%dT%H:%M:%fZ'))"]
            try? p.run(); p.waitUntilExit()
            await model.catchUp(id)
            model.focusedCard[id] = card // ahead of a card the conversation may already hold
            check("its card waits for the user", model.pendingProposal?.id == card && model.topics.first { $0.id == t.id }?.reminder == nil, model.pendingProposal as Any)
            snap("assistant-card")
            await key("\r", 36, .command)
            for _ in 0..<40 where model.topics.first(where: { $0.id == t.id })?.reminder == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await model.catchUp(id)
            let answered = model.transcripts[id]?.items.contains { if case .proposal(_, card, _, _, true?) = $0 { return true }; return false } == true
            check("⌘↵ applies it: the reminder is set, the card answered", model.topics.first { $0.id == t.id }?.reminder?.kind == "prod" && answered, model.topics.first { $0.id == t.id }?.reminder as Any)
            try? await model.engine.clearReminder(t.id)
            await model.refreshFeed()
            // An answer as the assistant writes it: its reads, its words with numbers, its tickets as cards.
            let ids = model.topics.filter { !$0.closed }.prefix(3).map(\.id)
            if ids.count == 3 {
              let groups = ##"{"groups":[{"title":"En cours","items":[{"topic_id":\##(ids[1]),"note":"#24229 bloque : changements demandés, #24230 peut partir"},{"topic_id":\##(ids[2]),"note":"CI rouge sur #24084 : à relancer"}]},{"title":"Attend la prod","items":[{"topic_id":\##(ids[0]),"note":"Lancer la migration quand c’est en prod"}]}]}"##
              for (type, data) in [("tool", #"{"id":"a1","name":"ToolSearch","input":{"query":"select:mcp__assistant__inbox_overview"}}"#),
                                   ("tool", #"{"id":"a2","name":"mcp__assistant__inbox_overview","input":{}}"#),
                                   ("text", ##"{"text":"Deux sujets avancent, **#\##(ids[1])** est le plus proche du merge. #19782 reste à voir avec Sam."}"##),
                                   ("tickets", groups)] {
                let q = Process()
                q.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
                q.arguments = [db, "INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (\(id), (SELECT ifnull(max(seq), 0) + 1 FROM agent_events WHERE agent_id = \(id)), '\(type)', '\(data.replacingOccurrences(of: "'", with: "''"))', strftime('%Y-%m-%dT%H:%M:%fZ'))"]
                try? q.run(); q.waitUntilExit()
              }
              await model.catchUp(id)
              let items = TranscriptItem.forAssistant(model.transcripts[id]?.items ?? [])
              check("the assistant's tickets come as cards", items.contains { if case .tickets(_, let g) = $0 { return g.count == 2 }; return false }, items.count)
              check("its plumbing goes: no tool search, its read is one line", !items.contains { if case .tool(_, _, "ToolSearch", _, _, _) = $0 { return true }; return false }
                && items.contains { if case .note(_, let n) = $0 { return n == tr("A lu l’inbox") }; return false }, "")
              try? await Task.sleep(for: .milliseconds(600))
              snap("assistant-board")
            }
          }
        }
        // Several conversations: ⇧⌘J a fresh one (the empty one when there is one), ⌥⌘↑↓ along the list, ⌘⌫ archives,
        // « Archivées » reopens, a conversation last used before today says so in its band.
        if model.onAssistant {
          window()?.makeFirstResponder(nil)
          let before = model.assistants.count
          await key("j", 38, [.command, .shift])
          for _ in 0..<40 where !(model.onAssistant && model.agent(model.visibleConversation ?? -1).map { !model.written($0) } == true) {
            try? await Task.sleep(for: .milliseconds(100))
          }
          let fresh = model.visibleConversation ?? -1
          check("⇧⌘J opens a fresh conversation, still no tab", model.agent(fresh).map { $0.kind == "assistant" && !model.written($0) } == true
            && !model.tabPages.contains(model.page) && model.assistants.contains { $0.id == fresh }, (model.page, before))
          let count = model.assistants.count
          window()?.makeFirstResponder(nil)
          await key("j", 38, [.command, .shift])
          try? await Task.sleep(for: .milliseconds(800))
          check("⇧⌘J again reuses the empty one: no pile of blank conversations", model.page == .pilot(fresh) && model.assistants.count == count, (model.page, model.assistants.map(\.id)))
          snap("assistant-list")
          if let i = model.assistants.firstIndex(where: { $0.id == fresh }), model.assistants.count > 1 {
            let d = i + 1 < model.assistants.count ? 1 : -1
            let other = model.assistants[i + d].id
            window()?.makeFirstResponder(nil)
            await key("", d > 0 ? 125 : 126, [.command, .option])
            check("⌥⌘\(d > 0 ? "↓" : "↑") goes to the next conversation of the list", model.page == .pilot(other), (model.page, other))
            await key("", d > 0 ? 126 : 125, [.command, .option])
            check("and back", model.page == .pilot(fresh), model.page)
          }
          // Written to yesterday: the band offers a fresh start, nothing ends.
          if let db = ProcessInfo.processInfo.environment["NOTION_INBOX_DB"] {
            let q = Process()
            q.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            q.arguments = [db, "INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (\(fresh), (SELECT ifnull(max(seq), 0) + 1 FROM agent_events WHERE agent_id = \(fresh)), 'user', '{\"text\":\"Selftest : hier soir\",\"from\":\"morgan\"}', strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-1 day')); UPDATE agent_events SET at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-1 day') WHERE agent_id = \(fresh)"]
            try? q.run(); q.waitUntilExit()
            await model.refreshAgents()
            let a = model.agent(fresh)
            check("a conversation last used before today shows the new-day band", a.map { Conversations.band(archived: false, last: $0.lastDate, written: model.written($0), tokens: $0.contextTokens) } == .newDay, a?.lastAt as Any)
            snap("assistant-newday")
          }
          window()?.makeFirstResponder(nil)
          await key("\u{8}", 51, .command)
          for _ in 0..<40 where model.agent(fresh)?.status != "ended" { try? await Task.sleep(for: .milliseconds(100)) }
          try? await Task.sleep(for: .milliseconds(300))
          check("⌘⌫ archives it: out of the list, another one in front", model.agent(fresh)?.status == "ended" && !model.assistants.contains { $0.id == fresh }
            && model.onAssistant && model.page != .pilot(fresh), (model.page, model.agent(fresh)?.status as Any))
          model.reopenConversation(fresh) // a click on its row in « Archivées »
          for _ in 0..<40 where model.page != .pilot(fresh) { try? await Task.sleep(for: .milliseconds(100)) }
          check("« Archivées » reopens it, in front", model.agent(fresh)?.status == "input" && model.page == .pilot(fresh), (model.page, model.agent(fresh)?.status as Any))
          model.archiveConversation(fresh) // the test inbox keeps its list as it was
          for _ in 0..<40 where model.agent(fresh)?.status != "ended" { try? await Task.sleep(for: .milliseconds(100)) }
        }
        model.pages = saved.0; model.go(saved.1)
        window()?.makeFirstResponder(nil) // the assistant's composer had the keyboard
        try? await Task.sleep(for: .milliseconds(200))
      }
      // Drag and drop, on tabs of their own (a space's among them: it moves like any tab); the bar is left as it was.
      do {
        let saved = (model.pages, model.page)
        let ts = [Page.space(.waiting)] + model.topics.prefix(3).map { Page.ticket($0.id) }
        if ts.count == 4 {
          model.pages = [ts[0]]; model.go(ts[0])
          for p in ts.dropFirst() { model.open(page: p) }
          // A drag on a tab must reach the tab: over a tab the window does not move, off it it does again.
          try? await Task.sleep(for: .milliseconds(400))
          if let w = window(), let frame = w.contentView?.superview {
            func find(_ v: NSView) -> [TabGrip.View] { (v as? TabGrip.View).map { [$0] } ?? v.subviews.flatMap(find) }
            let under = find(frame)
            if let v = under.first, let e = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                                 windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
              v.mouseEntered(with: e)
              check("over a tab the window does not move, so the tab can be dragged", !w.isMovable, under.count)
              v.mouseExited(with: e)
              check("off it, the bar moves the window again", w.isMovable, "")
            } else { check("every tab has the view that keeps the window still", false, under.count) }
            // A real drag, as the mouse sends it: down on a tab, dragged a few points at a time, up. The events go to
            // this app's own queue only (never the system's), and from there down the mouse's path: the run loop's
            // current event, the window's hit test, then the view that took the press gets the drag and the release.
            @MainActor func tabs() -> [NSRect] { find(frame).map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX } }
            @MainActor func mouse(_ type: NSEvent.EventType, _ at: NSPoint) async {
              guard let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                               pressure: type == .leftMouseUp ? 0 : 1) else { return }
              NSApp.postEvent(e, atStart: false) // the app's own queue, read as the mouse's events are
              try? await Task.sleep(for: .milliseconds(25))
            }
            // The pointer goes from `from` by `dx`, 3 points at a time; the tabs' order after every event.
            var gaps: [CGFloat] = [] // the drawn tab's left edge minus the pointer, after each event of the last drag
            @MainActor func drag(_ from: NSPoint, by dx: CGFloat, snapAt: CGFloat? = nil) async -> [[Page]] {
              var orders: [[Page]] = []
              gaps = []
              let shared = find(frame).first?.grip?.drag
              find(frame).first?.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: from, modifierFlags: [], timestamp: 0,
                windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!) // the pointer is over a tab
              await mouse(.leftMouseDown, from)
              var x: CGFloat = 0
              while abs(x) < abs(dx) {
                x += dx > 0 ? 3 : -3
                await mouse(.leftMouseDragged, NSPoint(x: from.x + x, y: from.y))
                orders.append(model.pages)
                if let d = shared, d.page != nil { gaps.append((d.x - (from.x + x)).rounded()) }
                if let s = snapAt, abs(x) >= s, abs(x) < s + 3 { try? await Task.sleep(for: .milliseconds(150)); snap("tab-drag-mid") }
              }
              await mouse(.leftMouseUp, NSPoint(x: from.x + dx, y: from.y))
              w.isMovable = true
              return orders
            }
            // How many times the order went back to one it had already left: a tab flickering in front of and behind
            // its neighbour.
            func flips(_ orders: [[Page]]) -> Int {
              var seen: [[Page]] = [], n = 0
              for o in orders where o != seen.last { if seen.contains(o) { n += 1 }; seen.append(o) }
              return n
            }
            let origin = w.frame
            // The tabs closed just before fade out: their views go once the bar has settled.
            for _ in 0..<40 where find(frame).count != model.tabPages.count { try? await Task.sleep(for: .milliseconds(100)) }
            let rects = tabs()
            if rects.count == 4 {
              let start = model.pages, width = rects[0].width
              let orders = await drag(NSPoint(x: rects[0].midX, y: rects[0].midY), by: width * 1.3, snapAt: width * 0.8)
              let path = orders.map { $0.firstIndex(of: start[0]) ?? -1 }
              print("drag: the dragged tab's index after each event \(path)")
              check("a tab dragged steadily right never flickers back", flips(orders) == 0 && zip(path, path.dropFirst()).allSatisfy { $0 <= $1 }, path)
              check("the dragged tab stays under the pointer through the swap, never pulled back by its slot",
                    // one 3-point step of slack: the check may read before the last event is handled; a pull back is a tab wide
                    gaps.count > 30 && (gaps.max()! - gaps.min()!) <= 3, Set(gaps))
              check("past half its neighbour it takes its place", model.pages == [start[1], start[0], start[2], start[3]], model.pages)
              check("dragging a tab does not move the window", w.frame == origin, w.frame)
              try? await Task.sleep(for: .milliseconds(300))
              let now = tabs() // tabs are as wide as their titles: to the second gap, by the real edges
              let back = await drag(NSPoint(x: now[3].midX, y: now[3].midY), by: now[1].minX - now[3].minX - 10)
              let path2 = back.map { $0.firstIndex(of: start[3]) ?? -1 }
              print("drag: back left \(path2)")
              check("dragged left past two tabs, it moves two slots, never back", flips(back) == 0 && zip(path2, path2.dropFirst()).allSatisfy { $0 >= $1 }
                && model.pages == [start[1], start[3], start[0], start[2]], (path2, model.pages))
              try? await Task.sleep(for: .milliseconds(300))
              // A click, no move: the tab comes to the front, the order stays.
              let before = model.pages, r = tabs()[2]
              model.go(before[0])
              await mouse(.leftMouseDown, NSPoint(x: r.midX - 20, y: r.midY))
              await mouse(.leftMouseUp, NSPoint(x: r.midX - 20, y: r.midY))
              try? await Task.sleep(for: .milliseconds(200))
              check("a click on a tab selects it, the order stays", model.page == before[2] && model.pages == before, (model.page, model.pages))
              // The bar's empty room, right of the tabs: no tab moves.
              let empty = NSPoint(x: tabs()[3].maxX + 120, y: r.midY)
              await mouse(.leftMouseDown, empty)
              for i in 1...10 { await mouse(.leftMouseDragged, NSPoint(x: empty.x - CGFloat(i) * 20, y: empty.y)) }
              await mouse(.leftMouseUp, NSPoint(x: empty.x - 200, y: empty.y))
              check("a drag on the bar's empty room reorders nothing", model.pages == before, model.pages)
              if w.frame != origin { w.setFrame(origin, display: true) }
              check("the space's tab was dragged like the others", start[0] == .space(.waiting) && model.pages.contains(.space(.waiting)), model.pages)
              model.pages = [ts[0]]; model.go(ts[0])
              for p in ts.dropFirst() { model.open(page: p) }
            } else { check("four tabs in the bar to drag", false, (rects.count, model.pages, find(frame).map { ($0.grip?.page as Any, $0.convert($0.bounds, to: nil), $0.window != nil) })) }
          }
          model.movePage(ts[3], to: ts[0])
          check("a dragged tab takes the place of the one it is dropped on", model.pages == [ts[3], ts[0], ts[1], ts[2]], model.pages)
          model.closeOtherPages(ts[1])
          check("closing the others keeps that one only, no tab spared", model.pages == [ts[1]] && model.page == ts[1], model.pages)
          model.closeAllPages()
          for _ in 0..<40 where !model.onAssistant { try? await Task.sleep(for: .milliseconds(100)) }
          check("closing them all leaves no tab, Crew in front", model.tabPages.isEmpty && model.onAssistant, (model.page, model.pages))
        }
        model.pages = saved.0; model.go(saved.1)
        Page.save(model.pages)
      }
      // One tab per space: the rail opens a space's tab, or brings it to the front; the others stay open.
      do {
        let saved = (model.pages, model.page)
        model.closeAllPages()
        model.setScope(.prs)
        model.setScope(.later)
        check("two rail icons give two space tabs, both open", model.pages == [.space(.prs), .space(.later)] && model.page == .space(.later), model.pages)
        check("the rail lights the space in front", model.railSpace == .later, model.railSpace as Any)
        model.setScope(.prs); model.setScope(.prs)
        check("the same icon twice: one tab, brought to the front", model.pages.filter { $0 == .space(.prs) }.count == 1 && model.pages.count == 2 && model.page == .space(.prs), model.pages)
        // A ticket opened from Tickets lands right after its tab, a second one after the first; the rail stays on Tickets.
        model.setScope(.new)
        let list = model.flat.map(\.topic)
        if list.count > 1 {
          model.select(list[0]); model.open(page: .ticket(list[0].id))
          let ti = model.pages.firstIndex(of: .space(.new))
          check("a ticket opened from Tickets lands right after its tab", ti != nil && model.pages.firstIndex(of: .ticket(list[0].id)) == ti! + 1, model.pages)
          check("and lights the Tickets icon", model.railSpace?.isTickets == true, model.railSpace as Any)
          model.setScope(.new)
          model.select(list[1]); model.open(page: .ticket(list[1].id))
          check("a second one from Tickets goes after the first", ti != nil && model.pages.firstIndex(of: .ticket(list[1].id)) == ti! + 2, model.pages)
          model.go(.space(.prs))
          model.select(list[0]); model.go(.ticket(list[0].id))
          check("a ticket's tab keeps the space it came from on the rail", model.railSpace?.isTickets == true, model.railSpace as Any)
        } else { check("two tickets in En cours to open", false, list.count) }
        // Each space keeps its list: T'attend's filter and cursor survive a trip to Tickets.
        // A filter that keeps a row (a word of its last ticket's title), the cursor on that ticket. T'attend's own list
        // when it holds one, else Tickets' (the test inbox may have nothing waiting).
        model.setScope(.waiting)
        let home: Scope = model.flat.isEmpty ? .new : .waiting, other: Scope = home == .waiting ? .new : .prs
        model.setScope(home)
        let mark = model.flat.last?.topic
        let word = mark?.bareTitle.split(separator: " ").map(String.init).max { $0.count < $1.count } ?? "is:open"
        model.query = word; model.queryChanged()
        if let mark { model.select(mark) }
        let kept = (model.query, model.selectedTopic)
        check("\(home.title) filtered, its cursor on a row", mark != nil && model.flat.contains { $0.topic.id == kept.1 }, (word, model.flat.map(\.topic.id)))
        model.setScope(other)
        check("another space has its own filter", model.query != word, model.query)
        model.setScope(home)
        check("back on \(home.title), its filter and cursor are as left", model.query == kept.0 && model.selectedTopic == kept.1, (model.query, model.selectedTopic as Any, kept))
        model.query = ""; model.queryChanged()
        // Closing every tab, one by one: none is left, Crew is in front.
        for p in model.pages { model.closePage(p) }
        for _ in 0..<40 where !model.onAssistant { try? await Task.sleep(for: .milliseconds(100)) }
        check("closing every tab leaves none, Crew in front", model.tabPages.isEmpty && model.onAssistant, (model.page, model.pages))
        model.pages = saved.0; model.go(saved.1)
        Page.save(model.pages)
      }
      // Tabs saved before space tabs and pinning gone: the pinned ones stay plain tabs, T'attend comes first.
      if let d = UserDefaults(suiteName: "local.notion-inbox.ide2.selftest.migration") {
        d.removeObject(forKey: "spaceTabs") // the one-time step runs again on every selftest
        d.set(["t12", "p7", "t13"], forKey: "openPages")
        d.set(["t12", "p7"], forKey: "pinnedPages")
        let restored = Page.restore(d)
        check("old tabs and pins migrate: a space tab first, no pinned key left",
              restored == [.space(.waiting), .ticket(12), .pilot(7), .ticket(13)] && d.object(forKey: "pinnedPages") == nil
                && d.stringArray(forKey: "openPages")?.first == "swaiting", (restored, d.dictionaryRepresentation()["pinnedPages"] as Any))
        d.set(["t12", "stickets", "sprs"], forKey: "openPages")
        check("a list with spaces is kept as saved", Page.restore(d) == [.ticket(12), .space(.new), .space(.prs)], Page.restore(d))
        d.set([String](), forKey: "openPages")
        check("once migrated, no tab stays no tab: Crew in front", Page.restore(d).isEmpty, Page.restore(d))
        d.set(["t12"], forKey: "openPages")
        check("once migrated, closing every space tab sticks: no T'attend added back", Page.restore(d) == [.ticket(12)], Page.restore(d))
        d.removePersistentDomain(forName: "local.notion-inbox.ide2.selftest.migration")
      }
      // Pilotes: a pilot in its tab, a ticket of its queue in the next one; the pilot never goes away.
      await key("g", 5); await key("p", 35)
      let pilot = model.pilots.first?.id
      check("G P: Pilotes, the cursor on its pilot", model.scope == .pilots && pilot != nil && model.pilotCursor == pilot && model.page == .space(.pilots), (model.scope, model.pilotCursor as Any))
      await key("\r", 36)
      check("↵ opens the pilot in a tab", pilot != nil && model.page == .pilot(pilot!) && model.selectedPilot == pilot, model.page as Any)
      if let pilot {
        await model.refreshQueue(pilot)
        let items = model.queues[pilot]?.waves.flatMap(\.items) ?? []
        if let item = items.first(where: { item in item.childId != nil && !model.pages.contains(.ticket(item.topicId)) && model.topics.contains { $0.id == item.topicId } }) {
          model.openQueued(item)
          let pi = model.pages.firstIndex(of: .pilot(pilot)), ti = model.pages.firstIndex(of: .ticket(item.topicId))
          check("a ticket of its queue opens in the tab right after the pilot's", model.page == .ticket(item.topicId) && pi != nil && ti == pi! + 1, model.pages)
          check("the ticket's breadcrumb goes back to its pilot", item.childId == nil || model.parentPilot(of: item.topicId) == pilot, model.parentPilot(of: item.topicId) as Any)
          if item.childId != nil {
            await key("[", 33, .command)
            check("⌘[ goes back to the pilot's tab", model.page == .pilot(pilot) && model.pages.contains(.ticket(item.topicId)), model.page as Any)
          }
          model.go(.ticket(item.topicId))
          // ⌥⌘↓ / ⌥⌘↑: the next ticket of the queue in the same tab, so walking 20 tickets keeps one tab.
          if item.childId != nil, let i = items.firstIndex(of: item), i + 1 < items.count,
             model.topics.contains(where: { $0.id == items[i + 1].topicId }), !model.pages.contains(.ticket(items[i + 1].topicId)) {
            let count = model.pages.count
            await key("\u{F701}", 125, [.command, .option])
            check("⌥⌘↓ opens the queue's next ticket in the same tab", model.page == .ticket(items[i + 1].topicId) && model.pages.count == count && !model.pages.contains(.ticket(item.topicId)), model.pages)
            model.stepQueue(to: item)
            check("and back, still one tab", model.page == .ticket(item.topicId) && model.pages.count == count, model.pages)
          }
          let bar = model.tabPages, at = bar.firstIndex(of: .ticket(item.topicId)) ?? 0
          await key("\t", 48, .control)
          check("⌃⇥ goes to the next tab, round the bar", model.page == bar[(at + 1) % bar.count], (model.page, bar))
          model.go(.ticket(item.topicId))
          model.closePage(.ticket(item.topicId))
          check("closing a tab shows its neighbour", !model.pages.contains(.ticket(item.topicId)) && model.page != .ticket(item.topicId), (model.page as Any, model.pages))
        } else { check("a pilot with a queue to test", false, items.count) }
      }
      // A finished turn stays in T'attend while its tab is in front, and leaves it once the user moves on.
      if let a = model.agents.first(where: { $0.status == "input" && $0.topicId != nil && $0.pending.isEmpty && $0.parentId == nil }),
         let t = model.topics.first(where: { $0.id == a.topicId && !$0.closed }) {
        model.setScope(.waiting) // leaving the tab in front marks it read: the turn made unread after
        model.seen[a.id] = 0
        let listed = { model.sections(for: .waiting).flatMap(\.rows).contains { $0.topic.id == t.id } }
        check("an unread finished turn is in T'attend", listed(), (model.scopeSections.map(\.title), model.query, model.page, ScopeRules.reason(t, agents: model.agents, seen: model.seen).map { "\($0.0)" } as Any))
        model.select(t)
        check("the cursor on it reads nothing", listed(), model.seen[a.id] as Any)
        model.open(page: .ticket(t.id))
        try? await Task.sleep(for: .milliseconds(300))
        check("it stays while its tab is in front", listed(), model.seen[a.id] as Any)
        model.setScope(.waiting)
        check("and leaves T'attend once left", !listed(), model.seen[a.id] as Any)
      } else { check("a resting agent on an open ticket to test T'attend", false, "none in the test inbox") }
      // A ticket opened from elsewhere: its tab, its space behind it.
      model.setScope(.waiting)
      if let todo = model.topics.first(where: { ScopeRules.inScope(.todo, $0) && ScopeRules.reason($0, agents: model.agents, seen: model.seen) == nil }) {
        model.focus(todo)
        check("a ticket opened from elsewhere: its tab, the rail on the space it lives in", model.page == .ticket(todo.id) && model.railSpace == model.home(todo)?.space, (model.railSpace as Any, model.page))
      }
      // Terminé (⌘D, a menu key that posted events do not reach) closes the ticket on screen, ⌘Z while its line
      // shows puts it back as it was.
      if case .ticket(let id) = model.page, let before = model.topics.first(where: { $0.id == id })?.state, before != "done",
         let done = model.topicActions.first(where: { $0.op == .status("done") }) {
        model.perform(done)
        for _ in 0..<40 where model.topics.first(where: { $0.id == id })?.state != "done" { try? await Task.sleep(for: .milliseconds(100)) }
        let closed = model.topics.first { $0.id == id }?.state
        await key("z", 6, .command)
        for _ in 0..<40 where model.topics.first(where: { $0.id == id })?.state != before { try? await Task.sleep(for: .milliseconds(100)) }
        check("Terminé closes the ticket, ⌘Z puts it back", closed == "done" && model.topics.first { $0.id == id }?.state == before,
              (before, closed as Any, model.topics.first { $0.id == id }?.state as Any))
      }
      // Réglages: the rail's gear opens their one tab and lights up; ⌘, (the app menu's item) brings it back; a value
      // edited in place is stored under its key on ↵, Esc leaves it as it was.
      do {
        check("the settings' tab survives a relaunch", Page(key: Page.settings.key) == .settings && Page(key: "swaiting") == .space(.waiting), Page.settings.key)
        @MainActor func clickGear() async {
          guard let w = window() else { return }
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 30, y: 28), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
              NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(60))
          }
          for _ in 0..<40 where !model.onSettings { try? await Task.sleep(for: .milliseconds(50)) }
        }
        model.setScope(.waiting)
        await clickGear()
        check("the rail's gear opens the settings in a tab", model.page == .settings && model.tabPages.contains(.settings), (model.page, model.pages))
        check("the gear is lit, no space is", model.onSettings && model.railSpace == nil, model.railSpace as Any)
        model.setScope(.waiting)
        await clickGear()
        check("twice, still one settings tab", model.pages.filter { $0 == .settings }.count == 1 && model.page == .settings, model.pages)
        model.setScope(.waiting)
        let item = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }
        if let item, let menu = item.menu { menu.performActionForItem(at: menu.index(of: item)) }
        try? await Task.sleep(for: .milliseconds(200))
        check("⌘, brings the settings' tab to the front, still one", item != nil && model.page == .settings && model.pages.filter { $0 == .settings }.count == 1,
              (item?.title as Any, model.page))
        try? await Task.sleep(for: .milliseconds(600))
        model.settingsEdit = Links.github.key
        try? await Task.sleep(for: .milliseconds(400))
        await type("x.test")
        await key("\r", 36)
        check("a link edited in place is stored under its key on ↵", Store.defaults.string(forKey: Links.github.key) == "x.test" && model.settingsEdit == nil
          && Links.url(Links.github) == "x.test", (Store.defaults.string(forKey: Links.github.key) as Any, model.settingsEdit as Any))
        model.settingsEdit = Links.notion.key
        try? await Task.sleep(for: .milliseconds(400))
        await type("zz")
        await key("\u{1b}", 53)
        check("Esc puts it back: nothing stored, the tab stays", Store.defaults.string(forKey: Links.notion.key) == nil && model.settingsEdit == nil && model.page == .settings,
              (Store.defaults.string(forKey: Links.notion.key) as Any, model.page))
        Links.set(Links.github, "")
        check("emptied, a link goes back to its default", Store.defaults.object(forKey: Links.github.key) == nil && Links.url(Links.github) == Links.github.fallback, Links.url(Links.github))
        model.closePage(.settings)
        check("closing the settings' tab works, the gear goes out", !model.pages.contains(.settings) && !model.onSettings, (model.page, model.pages))
        window()?.makeFirstResponder(nil)
      }
      // ⌘K from anywhere, with real keys: on the settings (no ticket) it opens; #id ↵ opens that ticket's tab; ⌘↵ adds a
      // tab behind, the front stays; Esc closes; ⌘F is the same palette.
      do {
        model.openSettings()
        window()?.makeFirstResponder(nil)
        await key("k", 40, .command)
        check("⌘K without a ticket opens the palette", model.paletteOpen && model.target == nil && model.page == .settings, (model.paletteOpen, model.page))
        try? await Task.sleep(for: .milliseconds(300))
        await type("#\(topic)")
        let first = { () -> Palette.Target? in if case .hit(let h)? = model.paletteRows.first { return h.target }; return nil }
        check("typing #\(topic) puts that ticket first", model.paletteQuery == "#\(topic)" && first() == .ticket(topic), (model.paletteQuery, first() as Any))
        await key("\r", 36)
        check("↵ opens its tab, in front", !model.paletteOpen && model.page == .ticket(topic), (model.paletteOpen, model.page))
        if let other = model.topics.first(where: { !$0.closed && $0.id != topic && !model.pages.contains(.ticket($0.id)) }) {
          await key("k", 40, .command)
          try? await Task.sleep(for: .milliseconds(300))
          await type("#\(other.id)")
          await key("\r", 36, .command)
          check("⌘↵ opens a result's tab behind, the front stays", !model.paletteOpen && model.pages.contains(.ticket(other.id)) && model.page == .ticket(topic),
                (model.page, model.pages))
        } else { check("another open ticket to open behind", false, "none") }
        await key("k", 40, .command)
        await key("\u{1b}", 53)
        check("Esc closes the palette", !model.paletteOpen, model.paletteOpen)
        model.openSettings() // ⌘F is the palette where no ticket is in front; on a ticket it stays Corriger
        await key("f", 3, .command)
        check("⌘F opens the same palette where no ticket is in front", model.paletteOpen && model.target == nil, (model.paletteOpen, model.page))
        await key("\u{1b}", 53)
        // The rail's magnifier, a real click: the same palette, empty, and the magnifier lit.
        let r = Rail.searchFrame
        if let w = window(), let h = w.contentView?.bounds.height, r != .zero {
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: r.midX, y: h - r.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
              NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(60))
          }
          for _ in 0..<20 where !model.paletteOpen { try? await Task.sleep(for: .milliseconds(50)) }
        }
        check("the rail's magnifier opens the palette, empty", model.paletteOpen && model.paletteQuery.isEmpty, (r, model.paletteOpen))
        await key("\u{1b}", 53)
      }
      // A ticket opened for a request lands on the agent asking, the oldest ask first; never switches under the user.
      // Two throwaway agents on an open ticket of the test inbox (cwd /tmp/asktab, ended at the end and before), a card
      // on the second one.
      if let db = ProcessInfo.processInfo.environment["NOTION_INBOX_DB"] {
        @discardableResult func sql(_ q: String) -> String {
          let p = Process(), out = Pipe()
          p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
          p.arguments = [db, q]
          p.standardOutput = out
          try? p.run(); p.waitUntilExit()
          return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let now = "strftime('%Y-%m-%dT%H:%M:%fZ')"
        sql("UPDATE agents SET status = 'ended' WHERE cwd = '/tmp/asktab'")
        await model.refreshAgents()
        func card(_ agent: Int, _ id: String, _ text: String, _ t: Int) {
          sql("""
            INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (\(agent), (SELECT ifnull(max(seq), 0) + 1 FROM agent_events WHERE agent_id = \(agent)),
            'proposal', json_object('id', '\(id)', 'reason', 'Les captures sont prêtes', 'actions', json_array(json_object('op', 'verify', 'topic_id', \(t), 'title', '', 'text', '\(text)'))), \(now))
            """)
        }
        if let t = model.topics.first(where: { !$0.closed && !$0.snoozed && model.askingAgent(of: $0.id) == nil && model.agents(of: $0.id).allSatisfy { $0.status == "ended" } }) {
          func agentRow() -> Int? {
            Int(sql("INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at) VALUES (\(t.id), 'chat', lower(hex(randomblob(16))), 'engine', '/tmp/asktab', 'input', \(now), \(now)) RETURNING id"))
          }
          if let a = agentRow(), let b = agentRow() {
            let tag = String(Int(Date().timeIntervalSince1970))
            card(b, "ask-b-\(tag)", "Ouvre /campaigns et vérifie le libellé du chip", t.id)
            await model.refreshAgents()
            model.setScope(.waiting)
            let row = model.sections(for: .waiting).flatMap(\.rows).first { $0.topic.id == t.id }
            check("a card on its 2nd agent puts the ticket in T'attend", row?.reason == .proposal, row?.reason as Any)
            model.select(t); model.openTicket(t.id, toRequest: true) // the T'attend row's click
            try? await Task.sleep(for: .milliseconds(400))
            check("opened from T'attend, it lands on the agent asking", model.page == .ticket(t.id) && model.shownTab == b, (model.page, model.shownTab as Any, a, b))
            snap("asktab-landed-light")
            NSApp.appearance = NSAppearance(named: .darkAqua); try? await Task.sleep(for: .milliseconds(300)); snap("asktab-landed-dark")
            NSApp.appearance = NSAppearance(named: .aqua)
            model.showTicket()
            try? await Task.sleep(for: .milliseconds(600))
            snap("asktab-ticketpage-light")
            NSApp.appearance = NSAppearance(named: .darkAqua); try? await Task.sleep(for: .milliseconds(300)); snap("asktab-ticketpage-dark")
            NSApp.appearance = NSAppearance(named: .aqua)
            // The user on agent A of the ticket: a new card on B shows on B's count, the sub-tab stays.
            model.show(a)
            card(b, "ask-b2-\(tag)", "Vérifie aussi le tooltip", t.id)
            await model.refreshAgents(); await model.catchUp(b) // the engine's stream brings it; written behind its back here
            try? await Task.sleep(for: .milliseconds(300))
            model.open(page: .ticket(t.id)) // opened again while in front (⌘K, a link): stays too
            check("on the ticket on agent A, a new card on B does not switch", model.shownTab == a && model.waiting(b).count == 2, (model.shownTab as Any, model.waiting(b).count))
            // "Proposé par" on B's card, from the ticket's page: B's sub-tab.
            model.showTicket()
            AgentLink(model, b)?.go()
            check("“Proposé par” brings its agent's sub-tab", model.page == .ticket(t.id) && model.shownTab == b, model.shownTab as Any)
            // Back to its tab another way (⌃⇥, the bar): the sub-tab the user left, even with B asking.
            model.show(a)
            model.setScope(.waiting)
            let bar = model.tabPages
            if let i = bar.firstIndex(of: .space(.waiting)), bar[(i + 1) % bar.count] != .ticket(t.id) {
              model.movePage(.ticket(t.id), to: bar[(i + 1) % bar.count])
            }
            await key("\t", 48, .control)
            check("⌃⇥ back to the ticket finds agent A, though B asks", model.page == .ticket(t.id) && model.shownTab == a, (model.page, model.shownTab as Any))
            model.setScope(.waiting)
            model.select(t); model.openTicket(t.id, toRequest: true)
            check("the T'attend row lands on B again, over the sub-tab left", model.shownTab == b, model.shownTab as Any)
            // ⌘K from T'attend: the same landing as the row.
            model.show(a)
            model.setScope(.waiting)
            await key("k", 40, .command)
            try? await Task.sleep(for: .milliseconds(300))
            await type("#\(t.id)")
            await key("\r", 36)
            try? await Task.sleep(for: .milliseconds(300))
            check("⌘K on the ticket lands on the agent asking, as T'attend", model.page == .ticket(t.id) && model.shownTab == b, (model.page, model.shownTab as Any))
            model.closePage(.ticket(t.id))
          } else { check("two throwaway agents for the asking tab", false, "insert failed") }
          sql("UPDATE agents SET status = 'ended' WHERE cwd = '/tmp/asktab'")
          await model.refreshAgents()
        } else { check("an open ticket without agents to test the asking tab", false, "none in the test inbox") }
      }
      // ⌘⌫ on a draft's row archives it: its agent ends, it leaves Brouillons. A throwaway draft of the test inbox.
      if let db = ProcessInfo.processInfo.environment["NOTION_INBOX_DB"] {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db, "INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at) VALUES (NULL, 'tickets', lower(hex(randomblob(16))), 'engine', '/tmp', 'input', strftime('%Y-%m-%dT%H:%M:%fZ'), strftime('%Y-%m-%dT%H:%M:%fZ')) RETURNING id"]
        p.standardOutput = out
        try? p.run(); p.waitUntilExit()
        let made = Int(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        check("a throwaway draft in the test inbox", made != nil, "insert failed")
        if let id = made {
          await model.refreshAgents()
          model.setScope(.drafts); model.pilotCursor = id
          window()?.makeFirstResponder(nil)
          await key("\u{8}", 51, .command)
          for _ in 0..<40 where model.agent(id)?.status != "ended" { try? await Task.sleep(for: .milliseconds(100)) }
          check("⌘⌫ on a draft archives it: it ends and leaves Brouillons", model.agent(id)?.status == "ended" && !model.drafters.contains { $0.id == id },
                model.agent(id)?.status as Any)
        }
      }
      // The screenshot gallery, on a ticket whose agents took some: Espace opens the viewer on the newest, → the next,
      // ↵ the agent's conversation at that moment, Esc closes.
      if let t = model.topics.first(where: { $0.id == topic }) {
        model.open(page: .ticket(t.id)); model.showTicket()
        await model.loadShots(t.id)
        let list = model.shots[t.id] ?? []
        if list.count > 1 {
          window()?.makeFirstResponder(nil)
          model.shotHover = nil
          await key(" ", 49)
          check("Espace on a ticket opens its newest screenshot", model.viewer?.id == list[0].id, model.viewer as Any)
          await key("", 124)
          check("→ the next one", model.viewer?.id == list[1].id, model.viewer as Any)
          await key("", 123); await key("", 123)
          check("← stops at the newest", model.viewer?.id == list[0].id, model.viewer as Any)
          await key("\u{1b}", 53)
          check("Esc closes the viewer, the ticket stays", model.viewer == nil && model.page == .ticket(t.id), (model.viewer as Any, model.page))
          await key(" ", 49); await key("\r", 36)
          check("↵ opens the agent's tab at the screenshot", model.viewer == nil && model.shownTab == list[0].agentId, (model.viewer as Any, model.shownTab as Any))
          // An inline screenshot of a conversation opens the same viewer, on itself.
          let inline = list[list.count - 1]
          model.openViewer(agent: inline.agentId, path: inline.path)
          for _ in 0..<20 where model.viewer == nil { try? await Task.sleep(for: .milliseconds(50)) }
          check("an inline screenshot opens the gallery's viewer on it", model.viewer?.id == inline.id, model.viewer as Any)
          check("…within its agent's screenshots only", model.viewer?.agent == inline.agentId
                && model.viewedList.allSatisfy { $0.agentId == inline.agentId }, model.viewedList.map(\.id))
          await key("\u{1b}", 53)
          // On an agent's tab, Espace opens that agent's screenshots only; the prompt line opens its tab at the message.
          let own = list.filter { $0.agentId == list[0].agentId }
          model.show(list[0].agentId)
          window()?.makeFirstResponder(nil)
          model.shotHover = nil
          await key(" ", 49)
          check("Espace on an agent's tab: its own screenshots", model.viewer?.agent == list[0].agentId && model.viewedList == own,
                (model.viewer as Any, model.viewedList.map(\.id)))
          await key("\u{1b}", 53)
          if let asked = list.first(where: { $0.promptSeq != nil }), let seq = asked.promptSeq {
            model.showInTranscript(asked, at: seq)
            check("« Demandé » opens the agent's tab at its prompt", model.shownTab == asked.agentId
                  && model.jump[asked.agentId] == seq, (model.shownTab as Any, model.jump[asked.agentId] as Any))
          }
        }
      }
      exit(failed ? 1 : 0)
    }
  }
}
