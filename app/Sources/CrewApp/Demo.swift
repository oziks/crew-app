import AppKit
import CrewCore
import SwiftUI

// `CrewApp --demo <scene>` (on the demo engine and inbox: demo/shoot.sh): plays one scene of the product video in
// Crew's own window, as a person would (a pointer that glides, typing at a human pace, pauses to read), and films the
// window (DemoRecorder). Like the selftest, every event goes to this window's own queue: never a global event, never
// the real mouse. The pointer is synthetic: its path is written beside the clip, the compositor draws it.
// DEMO_OUT=<dir>: where <scene>.mov and <scene>.raw.json go (shoot.sh makes the clip and its final json from them).
@MainActor
enum Demo {
  nonisolated static let scene: String? = {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--demo") else { return nil }
    return args.indices.contains(i + 1) ? args[i + 1] : "waiting"
  }()

  static func run(_ model: CrewModel, scene: String) {
    Task { @MainActor in await Director(model: model, scene: scene).play() }
  }

  // The demo's own defaults, from a first launch each time, with fictional links for the GitHub and Notion badges.
  static func prepare(_ d: UserDefaults) {
    d.set("https://github.example/tidy/app/pulls", forKey: Links.github.key)
    d.set("https://notion.example/tidy/alex", forKey: Links.notion.key)
    d.set([String: Int](), forKey: "seenSeq") // nothing read yet: finished turns show in T'attend
    AgentNames.store = d // never the user's own names for their agents
    d.set(["42": "fix #42"], forKey: "agentNames")
  }
}

@MainActor
final class Director {
  let model: CrewModel
  let scene: String
  let out: String
  var recorder: DemoRecorder?
  // The synthetic pointer, in window points (top-left origin): where it rests, and its moves.
  var at = CGPoint(x: 980, y: 640)
  struct Move { var t0: Double; var t1: Double; var from: CGPoint; var to: CGPoint }
  var moves: [Move] = []
  var presses: [(t: Double, down: Bool)] = []
  var focus: [[String: Any]] = []
  var keys: [[String: Any]] = []
  var marks: [[String: Any]] = []
  var tracks: [[String: Any]] = [] // where the compositor's targets are, every 0.2 s: a row moves when the list re-sorts
  var dead: [[Double]] = [] // clip stretches of pure waiting (an agent's tool lines scrolling), the only ones sped up
  var rng = SystemRandomNumberGenerator()

  init(model: CrewModel, scene: String) {
    self.model = model
    self.scene = scene
    out = ProcessInfo.processInfo.environment["DEMO_OUT"] ?? FileManager.default.currentDirectoryPath
  }

  var window: NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 900 } }
  var now: Double { recorder?.now ?? 0 }
  func sleep(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
  func say(_ s: String) { FileHandle.standardError.write(Data("demo: \(s)\n".utf8)) }

  // MARK: gestures

  // Glides to a point, eased, at a hand's pace (longer for longer distances).
  func glide(to p: CGPoint, duration: Double? = nil) async {
    let d = duration ?? min(0.9, max(0.35, hypot(p.x - at.x, p.y - at.y) / 1400 + 0.25))
    moves.append(Move(t0: now, t1: now + d, from: at, to: p))
    at = p
    await sleep(d)
  }

  func glide(to rect: CGRect?, dx: CGFloat = 0, dy: CGFloat = 0, duration: Double? = nil) async {
    guard let rect else { return }
    await glide(to: CGPoint(x: rect.midX + dx, y: rect.midY + dy), duration: duration)
  }

  // A real click at the pointer, posted to this window only.
  func click() async {
    guard let w = window, let v = w.contentView?.superview else { return }
    await sleep(0.12)
    let loc = NSPoint(x: at.x, y: v.bounds.height - at.y)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      presses.append((now, type == .leftMouseDown))
      if let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
        NSApp.postEvent(e, atStart: false)
      }
      await sleep(0.09)
    }
  }

  // A key, posted to this window; label: the keycap the video shows (nil: plain typing).
  func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], label: String? = nil) async {
    guard let w = window else { return }
    if let label { keys.append(["t": now, "text": label]) }
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                  isARepeat: false, keyCode: code) {
        NSApp.postEvent(e, atStart: false)
      }
    }
    await sleep(0.05)
  }

  // Types at about 12 characters a second, a little uneven, as a hand does;
  // brisk: about 20 a second, someone who knows what they want to say.
  func type(_ s: String, brisk: Bool = false) async {
    for c in s {
      await key(String(c), 0)
      await sleep(brisk ? Double.random(in: 0.03...0.06, using: &rng) + (c == " " ? 0.02 : 0)
                        : Double.random(in: 0.055...0.115, using: &rng) + (c == " " ? 0.04 : 0))
    }
  }

  // The rect worth zooming into now, for how long.
  func zoom(_ rect: CGRect?, hold: Double, _ label: String) {
    guard let r = rect else { say("no rect for \(label)"); return }
    focus.append(["t": now, "x": px(r.minX), "y": px(r.minY), "w": px(r.width), "h": px(r.height), "hold": hold, "label": label])
  }

  // Where a named target is now, for the compositor to point at (a GitHub or Notion card, a callout).
  func mark(_ name: String, _ rect: CGRect? = nil) {
    guard let r = rect ?? find(name) else { return }
    marks.append(["t": now, "name": name, "x": px(r.minX), "y": px(r.minY), "w": px(r.width), "h": px(r.height)])
  }

  // A target by its anchor's name (DemoAnchors).
  // Waits through dead time: the compositor may speed this stretch up (2x at most).
  func idle(_ body: () async -> Void) async {
    let t0 = now
    await body()
    dead.append([t0, now])
  }

  func find(_ name: String) -> CGRect? {
    let r = DemoAnchors.frames[name]
    if r == nil { say("no anchor \(name)") }
    return r
  }

  // Waits (up to max seconds) until the condition holds.
  func until(_ max: Double = 8, _ cond: () -> Bool) async {
    var waited = 0.0
    while !cond() && waited < max { await sleep(0.05); waited += 0.05 }
  }

  func px(_ v: CGFloat) -> Int { Int((v * 2).rounded()) }

  // MARK: run

  func play() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    await until(15) { !model.topics.isEmpty && model.connected && window != nil }
    guard let w = window, let v = w.contentView?.superview else { say("no window"); exit(1) }
    w.setContentSize(NSSize(width: 1440, height: 900))
    w.center()
    model.pages = [.space(.waiting)]; model.origins = [:]; model.spaces = [:]
    model.go(.space(.waiting))
    model.setScope(.waiting)
    await sleep(1.5)
    await setUp()
    await sleep(0.8)
    do { recorder = try DemoRecorder(view: v, to: URL(fileURLWithPath: out + "/" + scene + ".mov")) } catch { say("recorder: \(error)"); exit(1) }
    recorder?.begin()
    let watch = Task { await guardSheets() }
    let tracking = Task { await track() }
    await sleep(0.5) // a still to start on
    await act()
    watch.cancel()
    tracking.cancel()
    await sleep(0.6) // and one to end on
    let duration = now
    await recorder?.finish()
    say("\(scene): \(recorder?.frames ?? 0) frames, \(recorder?.dropped ?? 0) dropped, \(String(format: "%.2f", duration)) s, \(String(format: "%.0f", 1000 * (recorder?.busy ?? 0) / Double(max(recorder?.frames ?? 1, 1)))) ms a frame")
    write(duration: duration)
    exit(0)
  }

  static let tracked = ["pr-106", "notion-106", "col-pr", "col-notion", "side-pr-479"]
  func track() async {
    while !Task.isCancelled {
      for name in Self.tracked {
        if let r = DemoAnchors.frames[name] { tracks.append(["t": now, "name": name, "x": px(r.minX), "y": px(r.minY), "w": px(r.width), "h": px(r.height)]) }
      }
      try? await Task.sleep(for: .milliseconds(200))
    }
  }

  // A sheet the scene never opens (a stray key hitting a shortcut) fails the shoot rather than filming it.
  func guardSheets() async {
    while !Task.isCancelled {
      let stray = (model.launchDraft != nil && scene != "fix") ? "the context sheet"
        : (model.pilotDraft != nil && scene != "pilot") ? "the pilot sheet"
        : (scene == "pilot" && model.launchDraft != nil) ? "the context sheet" : nil
      if let stray { say("\(scene): \(stray) opened unexpectedly, shoot failed"); exit(3) }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  // The pointer every 1/60 s along its moves (eased), with the button's state.
  func write(duration: Double) {
    func ease(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
    var samples: [[String: Any]] = []
    let start = moves.first?.from ?? at
    var t = 0.0
    while t <= duration + 1e-9 {
      var p = start
      for m in moves where m.t0 <= t {
        let f = m.t1 <= m.t0 ? 1 : min(1, (t - m.t0) / (m.t1 - m.t0))
        let e = ease(f)
        p = CGPoint(x: m.from.x + (m.to.x - m.from.x) * e, y: m.from.y + (m.to.y - m.from.y) * e)
      }
      let down = presses.last { $0.t <= t }?.down ?? false
      samples.append(["t": (t * 1000).rounded() / 1000, "x": px(p.x), "y": px(p.y), "down": down])
      t += 1.0 / 60
    }
    let json: [String: Any] = ["width": 2880, "height": 1800, "fps": 60, "duration": (duration * 1000).rounded() / 1000,
                               "cursor": samples, "focus": focus, "keys": keys, "marks": marks, "dead": dead, "tracks": tracks]
    if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: URL(fileURLWithPath: out + "/" + scene + ".raw.json"))
    }
  }

  // MARK: scenes

  // The state before the camera rolls.
  func setUp() async {
    // The summaries the scenes open, loaded before: no "en cours…" placeholder on camera.
    for id in [104, 107, 110] {
      for await s in Summaries.watch(id) { model.summaries[id] = s; break }
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    switch scene {
    case "search", "fix":
      if scene == "fix", let t = model.topics.first(where: { $0.id == 104 }) {
        model.open(page: .ticket(t.id)); model.showTicket()
      }
    case "verify":
      model.open(page: .ticket(107)); model.show(41)
      await model.open(41)
    case "ci":
      model.open(page: .ticket(110)); model.show(42)
      await model.open(42)
    case "pilot":
      model.setScope(.todo)
    default: break
    }
  }

  func act() async {
    switch scene {
    case "waiting": await waiting()
    case "sync": await sync()
    case "search": await search()
    case "fix": await fix()
    case "verify": await verify()
    case "ci": await ci()
    case "pilot": await pilot()
    default: say("unknown scene \(scene)")
    }
  }

  // Paced for reading: the rows framed long enough for the compositor's GitHub then Notion callouts (3 s each).
  func waiting() async {
    let rows = [107, 115, 119, 110, 121, 101, 113, 116].compactMap { DemoAnchors.frames["row-\($0)"] }
    zoom(rows.reduce(rows.first) { $0?.union($1) }?.insetBy(dx: 0, dy: -50), hold: 6.6, "T’attend : ce qui attend \(CrewConfig.userName()), par raison")
    mark("col-pr"); mark("col-notion")
    await sleep(0.8)
    await glide(to: find("row-107"), dx: -120, duration: 1.0)
    await sleep(2.0)
    await glide(to: find("row-110"), dx: -140, duration: 1.0)
    await sleep(2.0)
    await glide(to: find("crew"), duration: 1.0)
    await click()
    await until(3) { model.onAssistant }
    await sleep(0.6)
    zoom(find("brief"), hold: 3.0, "Ta journée : le brief du jour")
    await glide(to: find("brief"), dx: -40, dy: -80, duration: 1.0)
    await sleep(2.6)
  }

  // GitHub and Notion feeding T'attend: #468 merges (the real PR watch, then the engine's merged card), the ticket's
  // Notion status follows, and the user closes it from the card. The feed is read at once rather than at its 30 s pass.
  // Paced for reading: 3 s for the GitHub card, then 3 s for the Notion one, one camera move for both.
  func sync() async {
    await sleep(0.4)
    try? await engine.demo("merge-468")
    await model.refreshFeed()
    await until(4) { model.topics.first { $0.id == 106 }?.prs.last?.state == "merged" && DemoAnchors.frames["pr-106"] != nil }
    await sleep(0.4)
    let cells = { () -> CGRect? in
      guard let p = DemoAnchors.frames["pr-106"], let n = DemoAnchors.frames["notion-106"] else { return nil }
      return p.union(n).insetBy(dx: -150, dy: -90)
    }
    zoom(cells(), hold: 7.0, "GitHub : #468 mergée, puis Notion : Ready for prod")
    await glide(to: find("pr-106"), dx: -20, dy: 6, duration: 0.9)
    mark("pr-106"); mark("col-pr")
    await sleep(2.8)
    try? await engine.demo("notion-106")
    await model.refreshFeed()
    await until(3) { model.topics.first { $0.id == 106 }?.notionStatus == "Ready for prod" }
    await sleep(0.2)
    mark("notion-106"); mark("col-notion")
    await glide(to: find("notion-106"), dx: -10, dy: 6, duration: 0.9)
    await sleep(2.6)
    // Rather than closing it now: a reminder to check it in prod tomorrow, asked to Crew in words.
    await glide(to: find("crew"), duration: 1.0)
    await click()
    await until(3) { model.onAssistant }
    await sleep(0.8)
    await glide(to: find("composer"), dx: -160, duration: 1.0)
    await click()
    await until(1) { model.composerFocused }
    if !model.composerFocused { model.focusComposer += 1; await until(2) { model.composerFocused } }
    guard model.composerFocused else { say("sync: the composer has no focus"); exit(3) }
    await type(Self.remindAsk, brisk: true)
    await sleep(0.6)
    await key("\r", 36, label: "↵")
    await idle { await until(8) { model.agent(46)?.openProposals.count == 2 } }
    await sleep(1.2)
    // Not closing it yet: the "clore" card set aside, the reminder card comes to the front.
    await glide(to: find("ignore-done"), duration: 1.0)
    await sleep(0.4)
    await click()
    await until(3) { DemoAnchors.frames["apply-remind"] != nil }
    await sleep(0.6)
    zoom(find("apply-remind")?.insetBy(dx: -40, dy: -150).offsetBy(dx: 300, dy: -100), hold: 4.0, "La carte « Rappel demain 10:00 »")
    await sleep(2.2)
    await glide(to: find("apply-remind"), duration: 1.0)
    await sleep(0.5)
    await click()
    await until(3) { model.topics.first { $0.id == 106 }?.reminder != nil }
    await sleep(1.6)
    // The next morning: the engine's reminder tick, on a clock moved forward; #106 is back in T'attend.
    model.go(.space(.waiting))
    model.setScope(.waiting)
    mark("next-day", CGRect(x: 0, y: 0, width: 1440, height: 900))
    await sleep(0.4)
    try? await engine.demo("next-day")
    await model.refreshFeed()
    await until(4) { model.topics.first { $0.id == 106 }?.unread == true }
    await sleep(2.4)
    zoom(find("row-106")?.insetBy(dx: 0, dy: -60), hold: 3.6, "#106 revient, son rappel avec")
    await glide(to: find("row-106"), dx: -160, duration: 1.0)
    await sleep(3.4)
  }

  func search() async {
    await glide(to: CGPoint(x: 760, y: 300))
    await sleep(0.2)
    await key("k", 40, .command, label: "⌘K")
    await until(2) { model.paletteOpen }
    await sleep(0.4)
    await type("export")
    await sleep(0.5)
    zoom(find("palette"), hold: 3.4, "Résultats groupés, correspondances en gras")
    await sleep(3.4)
    await key("\r", 36, label: "↵")
    await sleep(3.2)
  }

  func fix() async {
    await sleep(0.6)
    await glide(to: find("start-Corriger"), dx: -200, duration: 1.0)
    await sleep(0.5)
    await click()
    await until(3) { model.launchDraft != nil }
    await sleep(0.5)
    zoom(find("launch"), hold: 4.6, "Le contexte avant de lancer")
    await sleep(0.8)
    await type(Self.fixBrief, brisk: true)
    await sleep(2.0)
    await key("\r", 36, .command, label: "⌘↵")
    await until(5) { model.agents.contains { $0.topicId == 104 && $0.kind == "fix" } }
    await glide(to: CGPoint(x: 1260, y: 620), duration: 1.0)
    await until(20) { model.agents.first { $0.topicId == 104 && $0.kind == "fix" }?.status == "input" }
    await sleep(0.6)
    zoom(find("summary")?.insetBy(dx: -24, dy: -160).offsetBy(dx: 0, dy: -100), hold: 4.0, "La cause, le correctif, Fait / En cours / Suite")
    await sleep(4.4)
  }

  func verify() async {
    await sleep(0.6)
    zoom(find("apply")?.insetBy(dx: -40, dy: -150).offsetBy(dx: 300, dy: -100), hold: 3.0, "La carte « Vérifier dans le navigateur »")
    await sleep(1.6)
    await glide(to: find("apply"), duration: 1.0)
    await sleep(0.5)
    await click()
    await glide(to: CGPoint(x: 1260, y: 640), duration: 1.0)
    await idle { await until(20) { model.agent(41)?.status == "input" && (model.transcripts[41]?.items.count ?? 0) > 20 } }
    await sleep(0.4)
    zoom(find("shots"), hold: 4.0, "Les captures du navigateur de test")
    await sleep(4.4)
  }

  func ci() async {
    await sleep(0.5)
    mark("side-pr-479")
    try? await engine.demo("ci-red")
    await model.refreshFeed() // the feed's 30 s pass, now: the PR's red checks show at once
    await until(10) { model.agent(42)?.openProposals.isEmpty == false }
    await sleep(0.8)
    zoom(find("apply")?.insetBy(dx: -40, dy: -150).offsetBy(dx: 300, dy: -100), hold: 3.4, "La carte « Corriger la CI »")
    await sleep(1.8)
    await glide(to: find("apply"), duration: 1.0)
    await sleep(0.5)
    await click()
    await glide(to: CGPoint(x: 1260, y: 640), duration: 1.0)
    await idle { await until(25) { model.agent(42)?.status == "input" && model.topics.first { $0.id == 110 }?.prs.first?.review == "approved" } }
    await sleep(0.4)
    zoom(find("summary")?.insetBy(dx: -24, dy: -60), hold: 3.6, "CI verte, revue approuvée")
    mark("side-pr-479")
    await sleep(4.0)
  }

  // The intents typed on camera: short, the agents do the thinking. In the app's language, as the demo's content
  // (demo/fixtures, DEMO_LANG); the pilot's plan starts with planAnchor's words (demo/fixtures/script.mjs).
  static var en: Bool { L10n.isEnglish }
  static var fixBrief: String { en ? "Our customers open it in French Excel." : "Nos clients l’ouvrent dans Excel FR." }
  static var pilotBrief: String {
    en ? "Work through the Export queue. Check each render against the ticket’s Export v2 mockup."
      : "Dépile la file Export. Vérifie chaque rendu contre la maquette Export v2 du ticket."
  }
  static var remindAsk: String { en ? "Remind me tomorrow 10am to check #468 in prod." : "Rappelle-moi demain 10h de vérifier #468 en prod." }
  static var go: String { en ? "Go." : "Vas-y." }
  static var planAnchor: String { en ? "text-Plan for the" : "text-Plan pour le" }

  // A pilot on the Export queue: the user's intent typed, the pilot reads the queue, the Notion pages and the code, proposes
  // waves and waits; the user's go launches wave 1. Then #111's agent checks its PDF against the maquette in its test
  // browser, and back to the pilot for wave 2.
  func pilot() async {
    await sleep(0.3)
    await key("/", 44, label: "/")
    await sleep(0.3)
    await type("parent:export")
    await sleep(0.6)
    await key("d", 2, [.command, .shift], label: "⇧⌘D")
    await until(1) { model.pilotDraft != nil }
    if model.pilotDraft == nil { model.openPilotSheet() }
    model.pilotDraft?.parallel = 3
    await sleep(0.4)
    zoom(find("pilot-sheet"), hold: 7.4, "Une intention, en une ligne")
    await type(Self.pilotBrief, brisk: true)
    await sleep(2.2)
    await key("\r", 36, .command, label: "⌘↵")
    await until(5) { !model.pilots.isEmpty }
    await glide(to: CGPoint(x: 1000, y: 640), duration: 1.0)
    let pilotId = model.pilots.first?.id
    // The plan, proposed: read before the go.
    await idle { await until(25) { DemoAnchors.frames[Self.planAnchor] != nil } }
    await sleep(0.6)
    zoom(find(Self.planAnchor)?.insetBy(dx: -40, dy: -40), hold: 5.0, "Le plan du pilote")
    await sleep(5.2)
    // The user's go, in the pilot's composer: ↵ sends it.
    await glide(to: find("composer"), dx: -120, duration: 1.0)
    await click()
    await until(1) { model.composerFocused }
    if !model.composerFocused { say("pilot: click missed the composer at \(find("composer").map { "\($0)" } ?? "nil")"); model.focusComposer += 1 }
    await until(2) { model.composerFocused }
    guard model.composerFocused else { say("pilot: the composer has no focus"); exit(3) }
    await type(Self.go, brisk: true)
    await sleep(0.5)
    await key("\r", 36, label: "↵")
    await idle { await until(20) { model.agents.contains { $0.topicId == 111 && $0.parentId != nil } } }
    await sleep(2.0)
    // #111's agent, live: its edit, its tests, its PDF next to the maquette.
    if let child = model.agents.first(where: { $0.topicId == 111 && $0.parentId != nil }) {
      model.open(page: .ticket(111)); model.show(child.id)
      await model.open(child.id)
      await idle { await until(20) { DemoAnchors.frames["shots"] != nil && (model.transcripts[child.id]?.items.count ?? 0) > 6 } }
      await sleep(0.6)
      zoom(find("shots"), hold: 3.4, "Le PDF contre la maquette Export v2")
      await sleep(3.8)
      if let pilotId { model.open(page: .pilot(pilotId)) }
    }
    await idle { await until(40) { (model.pilots.first?.pilot?.done ?? 0) >= 5 } }
    await sleep(3.6)
  }

  var engine: EngineClient { EngineClient() }
}

// Where the demo's targets are drawn, in window points (top-left origin), by name: the pointer glides there and the
// compositor zooms there. Only measured in demo mode; otherwise the modifier is the view itself.
@MainActor
enum DemoAnchors {
  static var frames: [String: CGRect] = [:]
}

extension View {
  @ViewBuilder func demoAnchor(_ name: String) -> some View {
    if Demo.scene != nil {
      onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { r in MainActor.assumeIsolated { DemoAnchors.frames[name] = r } }
    } else {
      self
    }
  }
}
