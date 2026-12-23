import AppKit
import CrewCore
import CrewUI
import SwiftUI

// The Network view: Crew's whole environment as a living graph. The inbox in the middle, Notion and GitHub, the agents
// and their tickets, the repos they work in; real events travel the links as small lights. Built in four parts:
// CrewCore Network (the graph, its layout, the signals), NetworkStage (what moves on screen and when), NetworkCanvas
// (drawing, one frame at a time) and NetworkPage (gestures, the bar, the live or demo source).

// MARK: the stage: positions on screen, lights in flight, marks on nodes

@MainActor
final class NetworkStage {
  struct Particle { var edge: NetEdge; var from: String; var to: String; var tone: NetSignal.Tone; var start: Double; var duration: Double }
  struct Ring { var node: String; var kind: Kind; var tone: NetSignal.Tone; var at: Double
    enum Kind { case arrive, born, wave, fail }
  }
  struct Fading { var node: NetNode; var at: Double; var position: SIMD2<Double> }
  struct Logged { var at: Date; var what: String; var from: String; var to: String }

  var graph = NetGraph()
  var layout = NetLayout()
  var shown: [String: SIMD2<Double>] = [:] // where each node is drawn: eases toward its place in the layout
  var born: [String: Double] = [:]
  var fading: [Fading] = []
  var particles: [Particle] = []
  var rings: [Ring] = []
  var lit: [String: (at: Double, tone: NetSignal.Tone)] = [:] // per link: its last light, fading back
  var temporary: [String: (edge: NetEdge, until: Double)] = [:] // a link drawn only while two nodes talk
  var log: [String: [Logged]] = [:] // per link, its last events, for inspection
  var subs: [String: NetEffect.Spawn] = [:] // live sub-agents (Agent calls still running), joined to the graph

  // Camera: the world point at the middle of the view, and the zoom; eased toward their targets.
  var pan = SIMD2<Double>(0, 0), scale = 0.9
  var targetPan = SIMD2<Double>(0, 0), targetScale = 0.9
  var follow: String?
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  private var last = 0.0
  var fitted = false
  var autoFit = true // the camera frames the network as it grows, until the user pans or zooms
  var size: CGSize = .zero
  var hoverLight: [String: Double] = [:] // per node, its brightness under the hover, eased

  static var virtualNow: Double? // offscreen renders run on their own clock
  static func clock() -> Double { virtualNow ?? Date.timeIntervalSinceReferenceDate }

  // A new graph: new nodes emerge from their parent, removed ones fade, state changes leave a mark.
  func set(_ g: NetGraph) {
    let now = Self.clock()
    let before = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
    let first = graph.nodes.isEmpty
    for n in g.nodes {
      guard let o = before[n.id], o.state != n.state else { continue }
      switch n.state {
      case .failed: rings.append(Ring(node: n.id, kind: .fail, tone: .danger, at: now))
      case .done: rings.append(Ring(node: n.id, kind: .wave, tone: .success, at: now))
      case .idle where o.state == .working: rings.append(Ring(node: n.id, kind: .wave, tone: .success, at: now))
      default: break
      }
    }
    let ids = Set(g.nodes.map(\.id))
    for (id, n) in before where !ids.contains(id) {
      // An agent that ends leaves with its completion wave.
      if n.kind == .agent || n.kind == .pilot { rings.append(Ring(node: id, kind: .wave, tone: .success, at: now)) }
      fading.append(Fading(node: n, at: now, position: shown[id] ?? .zero))
      shown[id] = nil
    }
    graph = g
    layout.update(g, steps: first ? 420 : 170)
    for n in g.nodes where before[n.id] == nil {
      let origin = n.parent.flatMap { shown[$0] ?? layout.positions[$0] } ?? layout.positions[n.id] ?? .zero
      shown[n.id] = first ? layout.positions[n.id] : origin
      born[n.id] = first ? now - 10 : now
      if !first { rings.append(Ring(node: n.id, kind: .born, tone: .plain, at: now)) }
    }
    temporary = temporary.filter { ids.contains($0.value.edge.a) && ids.contains($0.value.edge.b) }
    if autoFit { fit(size); autoFit = true }
  }

  // A real event: a light from one node to another along their link (or a link drawn for the moment).
  func send(_ s: NetSignal) {
    guard graph.node(s.from) != nil, graph.node(s.to) != nil, s.from != s.to else { return }
    let now = Self.clock()
    let e = NetEdge(s.from, s.to)
    if !graph.edges.contains(e) { temporary[e.id] = (e, now + 5) }
    let d = distance(s.from, s.to)
    let duration = reduceMotion ? 0.35 : min(max(d / 260, 0.75), 1.9)
    // Several at once on the same link go one behind the other.
    let queued = particles.filter { $0.edge == e && $0.from == s.from && now - $0.start < 0.25 }.count
    particles.append(Particle(edge: e, from: s.from, to: s.to, tone: s.tone, start: now + Double(queued) * 0.18, duration: duration))
    log[e.id, default: []].insert(Logged(at: Date(), what: s.what, from: s.from, to: s.to), at: 0)
    if log[e.id]!.count > 12 { log[e.id]!.removeLast() }
  }

  func mark(_ node: String, _ m: NetMark) {
    let now = Self.clock()
    switch m {
    case .wave: rings.append(Ring(node: node, kind: .wave, tone: .success, at: now))
    case .fail: rings.append(Ring(node: node, kind: .fail, tone: .danger, at: now))
    case .born: rings.append(Ring(node: node, kind: .born, tone: .plain, at: now))
    case .ask: break // the waiting halo is the node's own state
    }
  }

  func distance(_ a: String, _ b: String) -> Double {
    guard let pa = shown[a], let pb = shown[b] else { return 200 }
    let d = pa - pb
    return (d * d).sum().squareRoot()
  }

  // One frame: nodes ease to their places, lights move on, what is over goes.
  func step(_ now: Double) {
    let dt = last == 0 ? 1 / 60 : min(now - last, 0.1)
    last = now
    let k = 1 - exp(-dt * 5.5) // a critically damped feel, the same at any frame rate
    for (id, target) in layout.positions {
      let p = shown[id] ?? target
      shown[id] = p + (target - p) * k
    }
    if let f = follow, let p = shown[f] { targetPan = p }
    let c = 1 - exp(-dt * 7)
    pan += (targetPan - pan) * c
    scale += (targetScale - scale) * c
    for p in particles where now >= p.start + p.duration {
      rings.append(Ring(node: p.to, kind: .arrive, tone: p.tone, at: now))
      lit[p.edge.id] = (now, p.tone)
    }
    for p in particles where now >= p.start && lit[p.edge.id].map({ now - $0.at > 0.05 }) ?? true {
      lit[p.edge.id] = (now, p.tone)
    }
    particles.removeAll { now >= $0.start + $0.duration }
    rings.removeAll { now - $0.at > ($0.kind == .wave ? 1.6 : $0.kind == .fail ? 1.4 : 0.9) }
    fading.removeAll { now - $0.at > 0.9 }
    temporary = temporary.filter { kv in kv.value.until > now || particles.contains { $0.edge.id == kv.key } }
    lit = lit.filter { now - $0.value.at < 2.2 }
  }

  // World ↔ screen.
  func screen(_ p: SIMD2<Double>, in size: CGSize) -> CGPoint {
    CGPoint(x: size.width / 2 + (p.x - pan.x) * scale, y: size.height / 2 + (p.y - pan.y) * scale)
  }
  func world(_ p: CGPoint, in size: CGSize) -> SIMD2<Double> {
    SIMD2((p.x - size.width / 2) / scale + pan.x, (p.y - size.height / 2) / scale + pan.y)
  }

  func node(at p: CGPoint, in size: CGSize) -> NetNode? {
    let w = world(p, in: size)
    return graph.nodes.sorted { $0.kind > $1.kind }.first { n in
      guard let q = shown[n.id] else { return false }
      let d = q - w
      return (d * d).sum().squareRoot() <= max(n.radius + 6 / scale, 9 / scale)
    }
  }

  // The link under the pointer: within a few points of its curve.
  func edge(at p: CGPoint, in size: CGSize) -> NetEdge? {
    var best: (NetEdge, CGFloat)?
    for e in graph.edges + temporary.values.map(\.edge) {
      guard let a = shown[e.a], let b = shown[e.b] else { continue }
      let (pa, pb) = (screen(a, in: size), screen(b, in: size))
      let c = NetworkCanvas.control(pa, pb, e)
      for i in 0...24 {
        let q = NetworkCanvas.bezier(pa, c, pb, Double(i) / 24)
        let d = hypot(q.x - p.x, q.y - p.y)
        if d < 6, d < best?.1 ?? .infinity { best = (e, d) }
      }
    }
    return best?.0
  }

  func fit(_ size: CGSize, ids: Set<String>? = nil) {
    let ps = graph.nodes.filter { ids?.contains($0.id) ?? true }.compactMap { layout.positions[$0.id] }
    guard let f = ps.first, size.width > 0 else { return }
    let (lo, hi) = ps.reduce((f, f)) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
    // The whole network: framed around the inbox, its anchor. A focus: around its own nodes.
    let center = ids == nil ? (layout.positions[NetworkBuild.inbox] ?? .zero) : (lo + hi) / 2
    let up: SIMD2<Double> = hi - center, down: SIMD2<Double> = center - lo
    let reach = pointwiseMax(up, down)
    let span = reach * 2 + SIMD2(220, 220)
    targetPan = center + SIMD2(0, 12)
    targetScale = min(max(min(size.width / span.x, (size.height - 110) / span.y), 0.35), ids == nil ? 1.7 : 2.4)
    follow = nil
  }
}

// MARK: drawing

enum NetworkCanvas {
  static func bezier(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    let u = 1 - t
    return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
  }
  // A gentle bend, always to the same side for a given link; a link drawn only for a talk bends more.
  static func control(_ a: CGPoint, _ b: CGPoint, _ e: NetEdge, bend: Double = 0.1) -> CGPoint {
    let sign: Double = e.id.utf8.reduce(0) { $0 &+ Int($1) } % 2 == 0 ? 1 : -1
    let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    let d = CGPoint(x: b.x - a.x, y: b.y - a.y)
    return CGPoint(x: m.x - d.y * bend * sign, y: m.y + d.x * bend * sign)
  }
  // A brand mark in a fixed color (a tile's mark keeps its color in light and dark), drawn large and scaled down.
  @MainActor static var marks: [String: NSImage] = [:]
  @MainActor static func mark(_ path: String, _ fill: String) -> NSImage {
    let key = fill + path.prefix(24)
    if let m = marks[key] { return m }
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill=""# + fill + #"" d=""# + path + #""/></svg>"#
    let img = NSImage(data: Data(svg.utf8)) ?? NSImage()
    img.size = NSSize(width: 64, height: 64)
    marks[key] = img
    return img
  }

  static func ease(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }

  static func color(_ tone: NetSignal.Tone) -> Color {
    switch tone {
    case .plain: Ink.bright
    case .accent: Ink.blueLight
    case .success: Ink.green
    case .warning: Ink.amberDot
    case .danger: Ink.red
    }
  }
  static func color(_ s: NetNode.State) -> Color {
    switch s {
    case .working: Ink.cyan
    case .waiting: Ink.amberDot
    case .failed: Ink.red
    case .done: Ink.green
    case .idle: Ink.muted
    }
  }

  struct Options { var labels = true; var hover: String?; var focus: Set<String>?; var dim: Set<String> = []; var activity: [String: AgentActivity] = [:]
    var stepNow: Date? = nil } // a replay: the step's elapsed time on the day's clock

  @MainActor
  static func draw(_ ctx: inout GraphicsContext, size: CGSize, stage s: NetworkStage, now: Double, options o: Options) {
    let breathe = s.reduceMotion ? 0 : sin(now * 2 * .pi / 2.8)
    // Hover (or a focus) keeps its neighbourhood bright, the rest steps back.
    let near: Set<String>? = o.hover.map { s.graph.neighbours($0).union([$0]) } ?? o.focus
    // Eased toward its target, so a hover fades the rest in a quarter second instead of at once.
    for n in s.graph.nodes {
      let target = o.dim.contains(n.id) ? 0.18 : near.map { $0.contains(n.id) ? 1 : 0.22 } ?? 1
      let cur = s.hoverLight[n.id] ?? target
      s.hoverLight[n.id] = cur + (target - cur) * 0.16
    }
    func alpha(_ id: String) -> Double { s.hoverLight[id] ?? 1 }
    // A slow drift, a point or two, so the network breathes even at rest.
    func at(_ id: String) -> CGPoint? {
      guard var p = s.shown[id] else { return nil }
      if !s.reduceMotion, id != NetworkBuild.inbox {
        let h = Double(id.utf8.reduce(0) { $0 &+ Int($1) } % 97)
        let dx: Double = sin(now / (5.5 + h / 40) + h)
        let dy: Double = cos(now / (6.5 + h / 50) + h * 1.3)
        p += SIMD2(dx, dy) * 1.6
      }
      return s.screen(p, in: size)
    }

    // The background: Crew's page, a dot grid fixed to the world so it moves with the pan.
    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Ink.side))
    let step = 28 * s.scale
    if step > 9 {
      let origin = s.screen(.zero, in: size)
      let x0 = origin.x.truncatingRemainder(dividingBy: step), y0 = origin.y.truncatingRemainder(dividingBy: step)
      var dots = Path()
      var y = y0 - step
      while y < size.height + step {
        var x = x0 - step
        while x < size.width + step { dots.addEllipse(in: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2)); x += step }
        y += step
      }
      ctx.fill(dots, with: .color(Ink.line.opacity(min(1, (step - 9) / 20))))
    }

    // Links: a hairline at rest, lit for a moment when something travels them.
    let edges = s.graph.edges.map { ($0, false) } + s.temporary.values.map { ($0.edge, true) }
    for (e, talk) in edges {
      guard let a = at(e.a), let b = at(e.b) else { continue }
      let c = control(a, b, e, bend: talk ? 0.28 : 0.1)
      var path = Path(); path.move(to: a); path.addQuadCurve(to: b, control: c)
      let fade = min(alpha(e.a), alpha(e.b))
      ctx.stroke(path, with: .color(Ink.text.opacity((talk ? 0.14 : 0.075) * fade)), lineWidth: talk ? 0.8 : 0.7)
      if let l = s.lit[e.id] {
        let k = max(0, 1 - (now - l.at) / 2.2)
        ctx.stroke(path, with: .color(color(l.tone).opacity(0.32 * k * k * fade)), lineWidth: 1.1)
      }
    }

    // Lights in flight: a head with a soft glow and a trail behind it along the curve.
    for p in s.particles where now >= p.start {
      guard let a = at(p.from), let b = at(p.to) else { continue }
      let c = control(a, b, p.edge, bend: s.temporary[p.edge.id] != nil ? 0.28 : 0.1)
      let fwd = p.edge.a == p.from
      let c2 = fwd ? c : control(b, a, p.edge, bend: s.temporary[p.edge.id] != nil ? 0.28 : 0.1)
      let raw = min(1, (now - p.start) / p.duration)
      let t = ease(raw)
      let col = color(p.tone)
      let head = bezier(a, fwd ? c : CGPoint(x: c2.x, y: c2.y), b, t)
      let z = min(max(s.scale, 0.7), 1.6)
      let trail = s.reduceMotion ? 0 : 22
      for i in stride(from: trail, through: 1, by: -1) {
        let tt = max(0, t - Double(i) * 0.011)
        let q = bezier(a, fwd ? c : c2, b, tt)
        let k = 1 - Double(i) / Double(trail + 1)
        let r = (0.7 + 1.8 * k) * z
        ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(col.opacity(0.42 * k * k)))
      }
      let glow = 17.0 * z
      ctx.fill(Path(ellipseIn: CGRect(x: head.x - glow, y: head.y - glow, width: 2 * glow, height: 2 * glow)),
               with: .radialGradient(Gradient(colors: [col.opacity(0.55), col.opacity(0)]), center: head, startRadius: 0, endRadius: glow))
      ctx.fill(Path(ellipseIn: CGRect(x: head.x - 2.8 * z, y: head.y - 2.8 * z, width: 5.6 * z, height: 5.6 * z)), with: .color(col))
      ctx.fill(Path(ellipseIn: CGRect(x: head.x - 1.2 * z, y: head.y - 1.2 * z, width: 2.4 * z, height: 2.4 * z)), with: .color(.white.opacity(0.85)))
    }

    // Rings: a light arriving, a node born, a completion wave, a failure.
    for r in s.rings {
      guard let p = at(r.node), let n = s.graph.node(r.node) ?? s.fading.first(where: { $0.node.id == r.node })?.node else { continue }
      let age = now - r.at
      let base = n.radius * s.scale
      let (span, life, width): (Double, Double, Double) = switch r.kind {
      case .arrive: (14, 0.9, 1.2)
      case .born: (22, 0.9, 1)
      case .wave: (46, 1.6, 1.4)
      case .fail: (16, 1.4, 1.6)
      }
      let k = min(1, age / life)
      var radius = base + span * (1 - pow(1 - k, 3))
      var opacity = (1 - k) * (r.kind == .arrive ? 0.55 : 0.7)
      if r.kind == .fail { radius = base + 4 + 8 * abs(sin(k * .pi * 2)); opacity = (1 - k) * 0.8 }
      ctx.stroke(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)),
                 with: .color(color(r.tone).opacity(opacity * alpha(r.node))), lineWidth: width)
    }

    // Nodes, the light ones last so tickets never hide an agent.
    let order = s.graph.nodes.sorted { $0.kind > $1.kind }
    for f in s.fading {
      let p = s.screen(f.position, in: size)
      let k = 1 - min(1, (now - f.at) / 0.9)
      let r = f.node.radius * s.scale * (0.6 + 0.4 * k)
      ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(Ink.muted.opacity(0.5 * k)))
    }
    for n in order {
      guard let p = at(n.id) else { continue }
      let a = alpha(n.id)
      let grow = min(1, (now - (s.born[n.id] ?? 0)) / 0.7)
      let r = n.radius * max(s.scale, 0.55) * (1 - pow(1 - grow, 3))
      guard r > 0.2 else { continue }
      var c = ctx
      c.opacity = a
      drawNode(&c, n, at: p, r: r, now: now, breathe: breathe, stage: s)
      if let act = o.activity[n.id], !s.reduceMotion { drawStep(&c, act, at: p, r: r, now: now) }
    }

    // Labels: the main nodes always, the tickets once zoomed in, an agent's line further in.
    guard o.labels else { return }
    for n in order.reversed() {
      guard let p = at(n.id) else { continue }
      let a = alpha(n.id)
      let show = switch n.kind {
      case .inbox, .service, .repo, .pilot, .agent: true
      case .task: s.scale > 1.25
      case .subagent: s.scale > 1.8
      }
      guard show, a > 0.3 else { continue }
      if n.kind == .task, let p = n.parent, s.graph.node(p)?.label == n.label { continue } // its agent says it already
      let r = n.radius * max(s.scale, 0.55)
      let main: Color = n.kind == .agent || n.kind == .pilot || n.kind == .inbox ? Ink.text : Ink.muted
      let size: CGFloat = n.kind == .task || n.kind == .subagent ? 9.5 : n.kind == .inbox ? 11.5 : 10.5
      let title = n.label.count > 34 ? String(n.label.prefix(33)) + "…" : n.label
      ctx.draw(Text(title).font(.system(size: size, weight: n.kind == .inbox ? .semibold : .medium)).foregroundColor(main.opacity(a)),
               at: CGPoint(x: p.x, y: p.y + r + (n.kind == .inbox ? 12 : 6)), anchor: .top)
      if n.kind == .agent || n.kind == .pilot {
        // Its step of work, live: what it does and for how long; else what it waits for.
        let step: (String, Color)? = o.activity[n.id].map { (stepText($0, now: o.stepNow ?? Date(timeIntervalSinceReferenceDate: now)), Ink.cyan) }
          ?? (n.state == .waiting ? (AgentState.needsOk.label, Ink.amberDot) : n.state == .failed ? (AgentState.failed.label, Ink.red) : nil)
        if let (line, col) = step {
          let cut = line.count > 44 ? String(line.prefix(43)) + "…" : line
          ctx.draw(Text(cut).font(.system(size: 10)).foregroundColor(col.opacity(0.9 * a)), at: CGPoint(x: p.x, y: p.y + r + 21), anchor: .top)
        }
      }
    }
  }

  // What the agent is doing, around its node: two arcs turning slowly while it thinks, faster and shorter while a tool
  // runs, a breathing ring while it writes.
  static func drawStep(_ ctx: inout GraphicsContext, _ a: AgentActivity, at p: CGPoint, r: Double, now: Double) {
    let R = r + 6
    switch a.state {
    case "writing":
      let k = (sin(now * 2 * .pi / 1.2) + 1) / 2
      ctx.stroke(Path(ellipseIn: CGRect(x: p.x - R, y: p.y - R, width: 2 * R, height: 2 * R)), with: .color(Ink.cyan.opacity(0.25 + 0.35 * k)), lineWidth: 1.2)
    default:
      let tool = a.state == "tool"
      let speed = tool ? 2.6 : 0.9
      let span = tool ? 0.5 : 1.1
      for i in 0..<2 {
        let start = now * speed + Double(i) * .pi
        var arc = Path()
        arc.addArc(center: p, radius: R, startAngle: .radians(start), endAngle: .radians(start + span), clockwise: false)
        ctx.stroke(arc, with: .color(Ink.cyan.opacity(0.75)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
      }
    }
  }

  static func stepText(_ a: AgentActivity, now: Date = Date()) -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let since = f.date(from: a.since) ?? ISO8601DateFormatter().date(from: a.since)
    var line = ActivityLine.label(a).replacingOccurrences(of: "…", with: "")
    if let s = since { line += " · " + ActivityLine.elapsed(now.timeIntervalSince(s)) }
    if let sub = a.subagents.first { line += " · " + sub.description }
    return line
  }

  @MainActor
  static func drawNode(_ ctx: inout GraphicsContext, _ n: NetNode, at p: CGPoint, r: Double, now: Double, breathe: Double, stage s: NetworkStage) {
    func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)) }
    func halo(_ col: Color, _ radius: Double, _ strength: Double) {
      ctx.fill(circle(radius), with: .radialGradient(Gradient(colors: [col.opacity(strength), col.opacity(0)]), center: p, startRadius: r * 0.6, endRadius: radius))
    }
    switch n.kind {
    case .inbox:
      halo(Ink.bright, r * 4.2, 0.07)
      ctx.stroke(circle(r * 1.45), with: .color(Ink.text.opacity(0.1)), lineWidth: 0.8)
      ctx.stroke(circle(r * 1.45 + 6 + 2 * breathe), with: .color(Ink.text.opacity(0.04)), lineWidth: 0.8)
      if let img = CrewFace.image {
        let side = r * 1.9
        let rect = CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side)
        var c = ctx
        c.clip(to: Path(roundedRect: rect, cornerRadius: side * 0.24, style: .continuous))
        c.draw(Image(nsImage: img).interpolation(.high), in: rect)
      } else {
        ctx.fill(circle(r), with: .color(Ink.bright))
      }
    case .service:
      // The app's own tile, as Crew's is: Notion white with its black mark, GitHub near-black with its white one.
      let notion = n.id == NetworkBuild.notion
      let side = r * 1.8
      let rect = CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side)
      let tile = Path(roundedRect: rect, cornerRadius: side * 0.24, style: .continuous)
      halo(Ink.bright, r * 2.6, 0.05)
      ctx.fill(tile, with: .color(notion ? Color(white: 0.98) : Color(red: 0.14, green: 0.16, blue: 0.18)))
      ctx.stroke(tile, with: .color(Color.white.opacity(notion ? 0 : 0.14)), lineWidth: 0.8)
      let mark = notion ? BrandMark.notion : BrandMark.github
      let m = side * 0.6
      ctx.draw(Image(nsImage: NetworkCanvas.mark(mark, notion ? "black" : "white")), in: CGRect(x: p.x - m / 2, y: p.y - m / 2, width: m, height: m))
    case .repo:
      let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
      ctx.fill(Path(roundedRect: rect, cornerRadius: r * 0.42, style: .continuous), with: .color(Ink.side))
      ctx.stroke(Path(roundedRect: rect, cornerRadius: r * 0.42, style: .continuous), with: .color(Ink.muted.opacity(0.7)), lineWidth: 1)
      ctx.fill(circle(r * 0.28), with: .color(Ink.muted.opacity(0.8)))
    case .pilot, .agent:
      let col = color(n.state)
      switch n.state {
      case .working: halo(Ink.cyan, r * (3 + 0.35 * breathe), 0.2 + 0.06 * breathe)
      case .waiting:
        let k = (sin(now * 2 * .pi / 1.9) + 1) / 2
        halo(Ink.amberDot, r * 3.4, 0.16 + 0.12 * k)
        ctx.stroke(circle(r + 4 + 3 * k), with: .color(Ink.amberDot.opacity(0.35 * (1 - k) + 0.15)), lineWidth: 1)
      case .failed: halo(Ink.red, r * 2.6, 0.16)
      default: break
      }
      if n.kind == .pilot {
        ctx.fill(circle(r), with: .color(Ink.side))
        ctx.stroke(circle(r), with: .color(Ink.text.opacity(0.55)), lineWidth: 1.1)
        ctx.fill(circle(r * 0.45), with: .color(col))
      } else {
        ctx.fill(circle(r), with: .color(n.state == .idle ? Ink.side : col.opacity(0.95)))
        ctx.stroke(circle(r), with: .color(n.state == .idle ? Ink.muted : Ink.bright.opacity(0.25)), lineWidth: 1)
      }
    case .subagent:
      ctx.fill(circle(r), with: .color(Ink.cyan.opacity(0.75)))
    case .task:
      ctx.fill(circle(r), with: .color(Ink.faint.opacity(0.75)))
    }
  }
}

// MARK: the page

struct NetworkPage: View {
  @Bindable var model: CrewModel
  @State private var stage = NetworkStage()
  @State private var labels = true
  @State private var secondary = false
  @State private var resting = false // the agents at rest too
  @State private var filter: Filter = .all
  @State private var hover: String?
  @State private var focus: Set<String>?
  @State private var inspected: (edge: NetEdge, at: CGPoint)?
  @State private var size: CGSize = .zero
  @State private var drag: (node: String?, start: SIMD2<Double>)?
  @State private var zoomStart: Double?
  @State private var demo = NetworkDemo()
  @State private var scrollMonitor: Any?

  enum Filter: Hashable { case all, working, waiting, repo(String) }

  var live: NetGraph { Self.live(model, stage, secondary: secondary, resting: resting) }

  static func waitingIds(_ model: CrewModel) -> Set<Int> {
    Set(model.agents.filter { $0.status != "ended" && (!$0.pending.isEmpty || !model.waiting($0.id).isEmpty) }.map(\.id))
  }

  static func live(_ model: CrewModel, _ stage: NetworkStage, secondary: Bool, resting: Bool) -> NetGraph {
    withSubs(NetworkBuild.graph(topics: model.topics, agents: model.agents, waiting: waitingIds(model), secondary: secondary, resting: resting, hidden: model.closedTabs), stage)
  }

  // The live sub-agents (Agent calls still running), joined under their agent.
  static func withSubs(_ graph: NetGraph, _ stage: NetworkStage) -> NetGraph {
    var g = graph
    for s in stage.subs.values.sorted(by: { $0.id < $1.id }) where g.node(s.parent) != nil {
      g.nodes.append(NetNode(id: s.id, kind: .subagent, label: s.label, parent: s.parent, state: .working))
      g.edges.append(NetEdge(s.id, s.parent))
    }
    return g
  }

  // A live event: its lights and marks; a sub-agent joins the graph while its call runs.
  static func ingest(_ e: EngineEvent, model: CrewModel, stage: NetworkStage, secondary: Bool) {
    let a = model.agent(e.agentId)
    let topic = a?.topicId.flatMap { t in model.topics.first { $0.id == t } }
    let fx = NetworkSignals.effect(e, agent: a, repo: NetworkBuild.repo(cwd: a?.cwd, prURL: topic?.prs.first?.url))
    apply(fx, agentId: e.agentId, stage: stage) { live(model, stage, secondary: secondary, resting: false) }
  }

  // An event's effect on the stage, live or replayed: a sub-agent joins or leaves (the graph again), lights, marks.
  static func apply(_ fx: NetEffect, agentId: Int, stage: NetworkStage, graph: () -> NetGraph) {
    var changed = false
    if let s = fx.spawn { stage.subs[s.id] = s; changed = true }
    if let id = fx.end, stage.subs.removeValue(forKey: id) != nil {
      stage.send(NetSignal(from: id, to: "agent:\(agentId)", what: tr("rapport")))
      changed = true
    }
    if changed { stage.set(graph()) }
    for s in fx.signals { stage.send(s) }
    for m in fx.marks { stage.mark(m.node, m.mark) }
  }

  var dimmed: Set<String> {
    let g = stage.graph
    switch filter {
    case .all: return []
    case .working: return Set(g.nodes.filter { ($0.kind == .agent || $0.kind == .pilot || $0.kind == .subagent) && $0.state != .working }.map(\.id))
    case .waiting: return Set(g.nodes.filter { ($0.kind == .agent || $0.kind == .pilot) && $0.state != .waiting }.map(\.id))
    case .repo(let r):
      let id = "repo:" + r
      let agents = g.neighbours(id).filter { g.node($0)?.kind == .agent }
      let keep = agents.union(agents.flatMap { g.neighbours($0) }).union([id, NetworkBuild.inbox, NetworkBuild.github])
      return Set(g.nodes.map(\.id)).subtracting(keep)
    }
  }

  var body: some View {
    GeometryReader { geo in
      TimelineView(.animation(minimumInterval: 1 / 60, paused: false)) { tl in
        let now = tl.date.timeIntervalSinceReferenceDate
        Canvas(rendersAsynchronously: false) { ctx, size in
          if model.networkDemo { demo.tick(now, stage: stage) }
          stage.step(now)
          NetworkCanvas.draw(&ctx, size: size, stage: stage, now: now,
                             options: .init(labels: labels, hover: hover, focus: focus, dim: dimmed,
                                            activity: model.networkDemo ? demo.activity : Dictionary(uniqueKeysWithValues: model.activities.map { ("agent:\($0.key)", $0.value) })))
        }
      }
      .contentShape(Rectangle())
      .gesture(dragGesture(geo.size))
      .simultaneousGesture(MagnifyGesture().onChanged { v in
        if zoomStart == nil { zoomStart = stage.targetScale }
        stage.targetScale = min(max((zoomStart ?? 1) * v.magnification, 0.3), 4)
        stage.autoFit = false
      }.onEnded { _ in zoomStart = nil })
      .onTapGesture(count: 2) { p in doubleClick(p, geo.size) }
      .onTapGesture(count: 1) { p in click(p, geo.size) }
      .onContinuousHover { phase in
        if case .active(let p) = phase {
          let id = stage.node(at: p, in: geo.size)?.id
          if id != hover { hover = id }
          if id != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        } else { hover = nil; NSCursor.arrow.set() }
      }
      .onAppear { size = geo.size; start() }
      .onChange(of: geo.size) { _, s in size = s; stage.size = s; if stage.autoFit { stage.fit(s); stage.autoFit = true } }
      .onDisappear { if let m = scrollMonitor { NSEvent.removeMonitor(m) }; scrollMonitor = nil; model.networkSink = nil }
      .overlay(alignment: .topTrailing) { bar.padding(14) }
      .overlay(alignment: .bottomLeading) { legend.padding(16) }
      .overlay(alignment: .bottomTrailing) { restingChip.padding(16) }
      .overlay(alignment: .topLeading) { inspector }
      .overlay(alignment: .top) {
        if model.networkDemo {
          Text(tr("Démo · événements simulés")).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.faint)
            .padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(Ink.fill)).padding(.top, 16)
        }
      }
    }
    .background(Ink.side)
    .onChange(of: model.agents) { _, _ in if !model.networkDemo { stage.set(live) } }
    .onChange(of: model.topics) { old, new in
      guard !model.networkDemo else { return }
      stage.set(live)
      // A ticket new to the inbox came from Notion; a PR new on a ticket, from GitHub.
      let before = Dictionary(old.map { ($0.id, $0.prs.count) }, uniquingKeysWith: { a, _ in a })
      for t in new {
        if before[t.id] == nil, !old.isEmpty { stage.send(NetSignal(from: NetworkBuild.notion, to: NetworkBuild.inbox, what: tr("nouveau ticket #%d", t.id))) }
        else if let n = before[t.id], t.prs.count > n { stage.send(NetSignal(from: NetworkBuild.github, to: NetworkBuild.inbox, tone: .success, what: "PR #\(t.prs.last?.number ?? 0)")) }
      }
    }
    .onChange(of: secondary) { _, _ in if !model.networkDemo { stage.set(live) } }
    .onChange(of: resting) { _, _ in if !model.networkDemo { stage.set(live) } }
    .onChange(of: model.networkDemo) { _, on in reset(demo: on) }
    .focusable()
    .focusEffectDisabled()
    .onKeyPress("f") { stage.fit(size); stage.autoFit = true; focus = nil; return .handled }
    .onKeyPress("l") { labels.toggle(); return .handled }
    .onKeyPress(.escape) { focus = nil; inspected = nil; stage.follow = nil; return .handled }
  }

  func start() {
    stage.size = size
    reset(demo: model.networkDemo)
    // The wheel zooms, around the pointer, as in a map.
    scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [stage] e in
      guard model.page == .network, let w = e.window, let v = w.contentView else { return e }
      let p = v.convert(e.locationInWindow, from: nil)
      _ = p
      let k = exp(-e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.004 : 0.04))
      stage.targetScale = min(max(stage.targetScale * k, 0.3), 4)
      stage.autoFit = false
      return nil
    }
  }

  func reset(demo on: Bool) {
    stage = NetworkStage()
    stage.size = size
    model.networkSink = on ? nil : { [model, stage, secondary] e in Self.ingest(e, model: model, stage: stage, secondary: secondary) }
    if on { demo = NetworkDemo() } else { stage.set(live) }
    stage.fitted = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { stage.fit(size); stage.pan = stage.targetPan; stage.scale = stage.targetScale }
  }

  func dragGesture(_ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 3)
      .onChanged { v in
        if drag == nil {
          let n = stage.node(at: v.startLocation, in: size)
          drag = (n?.id, n == nil ? stage.targetPan : .zero)
          if n == nil { stage.follow = nil; stage.autoFit = false }
        }
        guard let d = drag else { return }
        if let id = d.node {
          let w = stage.world(v.location, in: size)
          stage.layout.positions[id] = w
          stage.layout.pinned.insert(id)
          stage.shown[id] = w
        } else {
          stage.targetPan = d.start - SIMD2(v.translation.width, v.translation.height) / stage.scale
          stage.pan = stage.targetPan
        }
      }
      .onEnded { _ in drag = nil }
  }

  func click(_ p: CGPoint, _ size: CGSize) {
    inspected = nil
    if let n = stage.node(at: p, in: size) {
      if let a = n.agentId {
        if let t = n.topicId, model.agent(a)?.kind != "pilot" { model.pendingAgent[t] = a; model.openTicket(t, toRequest: n.state == .waiting) }
        else { model.open(page: .pilot(a)) }
      } else if let t = n.topicId { model.openTicket(t, toRequest: false) }
      return
    }
    if let e = stage.edge(at: p, in: size) { inspected = (e, p) }
  }

  func doubleClick(_ p: CGPoint, _ size: CGSize) {
    guard let n = stage.node(at: p, in: size) else { focus = nil; stage.fit(size); return }
    let near = stage.graph.neighbours(n.id).union([n.id])
    focus = near
    stage.fit(size, ids: near)
  }

  // MARK: chrome

  var bar: some View {
    HStack(spacing: 6) {
      BarButton(title: tr("Ajuster"), key: "F") { focus = nil; stage.fit(size); stage.autoFit = true }
      Menu {
        let agents = stage.graph.nodes.filter { ($0.kind == .agent || $0.kind == .pilot) }
        if agents.isEmpty { Text(tr("Aucun agent")) }
        ForEach(agents) { n in Button(n.state == .working ? tr("%@  · travaille", n.label) : n.label) { stage.follow = n.id; stage.targetScale = max(stage.targetScale, 1.6) } }
        if stage.follow != nil { Divider(); Button(tr("Arrêter de suivre")) { stage.follow = nil } }
      } label: { BarLabel(title: stage.follow.flatMap { stage.graph.node($0)?.label }.map { tr("Suivre · %@", $0) } ?? tr("Suivre")) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      Menu {
        Picker(tr("Filtre"), selection: $filter) {
          Text(tr("Tout")).tag(Filter.all)
          Text(AgentState.working.head).tag(Filter.working)
          Text(AgentState.needsOk.head).tag(Filter.waiting)
          let repos = stage.graph.nodes.filter { $0.kind == .repo }.map(\.label)
          if !repos.isEmpty { Divider() }
          ForEach(repos, id: \.self) { Text($0).tag(Filter.repo($0)) }
        }.pickerStyle(.inline)
      } label: { BarLabel(title: filterTitle) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      BarToggle(title: tr("Libellés"), on: $labels)
      if !model.networkDemo { BarToggle(title: tr("Tous les tickets"), on: $secondary) }
      BarButton(title: tr("Plein écran")) { NSApp.keyWindow?.toggleFullScreen(nil) }
    }
  }

  var filterTitle: String {
    switch filter {
    case .all: tr("Filtre")
    case .working: AgentState.working.head
    case .waiting: AgentState.needsOk.head
    case .repo(let r): r
    }
  }

  // The agents at rest, out of the picture by default: their count, a click shows them.
  @ViewBuilder var restingChip: some View {
    let waiting = Self.waitingIds(model)
    let shown = Set(NetworkBuild.graph(topics: model.topics, agents: model.agents, waiting: waiting, hidden: model.closedTabs).nodes.compactMap(\.agentId))
    let n = model.agents.filter { shown.contains($0.id) && !NetworkBuild.active($0, waiting: waiting) && $0.kind != "pilot" }.count
    if !model.networkDemo, n > 0 {
      BarToggle(title: resting ? tr("Masquer les %d en pause", n) : tr("%d en pause", n), on: $resting)
    }
  }

  var legend: some View {
    HStack(spacing: 14) {
      LegendDot(color: Ink.cyan, label: tr("travaille (l’arc tourne : il réfléchit)"))
      LegendDot(color: Ink.amberDot, label: AgentState.needsOk.label)
      LegendDot(color: Ink.red, label: AgentState.failed.label)
      LegendDot(color: Ink.green, label: tr("terminé, PR"))
      LegendDot(color: Ink.blueLight, label: tr("vers toi"))
    }
    .font(.system(size: 11)).foregroundStyle(Ink.faint)
  }

  @ViewBuilder var inspector: some View {
    if let (e, p) = inspected {
      let name = { (id: String) in stage.graph.node(id)?.label ?? id }
      let events = stage.log[e.id] ?? []
      VStack(alignment: .leading, spacing: 6) {
        Text("\(name(e.a))  ↔  \(name(e.b))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.bright)
        if events.isEmpty {
          Text(tr("Rien n’est passé par ce lien depuis l’ouverture.")).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        }
        ForEach(Array(events.prefix(8).enumerated()), id: \.offset) { _, l in
          HStack(spacing: 8) {
            Text(Clock.ago(l.at)).font(.mono(10.5)).foregroundStyle(Ink.faint).frame(width: 46, alignment: .leading)
            Text("\(name(l.from)) → \(name(l.to))").font(.system(size: 11.5)).foregroundStyle(Ink.muted)
            Text(l.what).font(.system(size: 11.5)).foregroundStyle(Ink.text).lineLimit(1)
          }
        }
      }
      .padding(12)
      .frame(width: 330, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.raised))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Ink.line))
      .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
      .offset(x: min(p.x + 12, max(size.width - 344, 0)), y: min(p.y + 12, max(size.height - 220, 0)))
    }
  }
}

private struct BarLabel: View {
  var title: String
  var body: some View {
    Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.muted)
      .padding(.horizontal, 10).frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.fill))
  }
}

private struct BarButton: View {
  var title: String
  var key: String = ""
  var action: () -> Void
  @State private var hovered = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(hovered ? Ink.bright : Ink.muted)
        if !key.isEmpty { Text(key).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Ink.faint) }
      }
      .padding(.horizontal, 10).frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered ? Ink.fillStrong : Ink.fill))
    }
    .buttonStyle(.plain).onHover { hovered = $0 }
  }
}

private struct BarToggle: View {
  var title: String
  @Binding var on: Bool
  var body: some View {
    Button { on.toggle() } label: {
      Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? Ink.bright : Ink.muted)
        .padding(.horizontal, 10).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Ink.fillStrong : Ink.fill))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(on ? Ink.line : .clear))
    }
    .buttonStyle(.plain)
  }
}

private struct LegendDot: View {
  var color: Color
  var label: String
  var body: some View {
    HStack(spacing: 6) { Circle().fill(color).frame(width: 6, height: 6); Text(label) }
  }
}

// Offscreen frames of the demo, without a window or a display: --render-network <dir> [w h]. Runs the demo on a virtual
// clock at 60 steps a second and draws frame_<seconds>.png at a few moments, and a burst (every 1/15 s) for the motion.
enum NetworkRender {
  @MainActor static func run(to dir: String, size: CGSize = CGSize(width: 1600, height: 1000)) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    let stage = NetworkStage(), demo = NetworkDemo()
    stage.size = size
    stage.reduceMotion = false
    let t0 = 800_000_000.0
    let moments: Set<Int> = [60 * 4, 60 * 9, 60 * 14, 60 * 22, 60 * 30]
    let burst = (60 * 24)..<(60 * 26)
    for f in 0...(60 * 31) {
      let now = t0 + Double(f) / 60
      NetworkStage.virtualNow = now
      demo.tick(now, stage: stage)
      stage.step(now)
      let inBurst = burst.contains(f) && f % 4 == 0
      guard moments.contains(f) || inBurst else { continue }
      let name = inBurst ? String(format: "burst_%03d", (f - burst.lowerBound) / 4) : "frame_\(f / 60)s"
      let view = Canvas(rendersAsynchronously: false) { ctx, sz in
        NetworkCanvas.draw(&ctx, size: sz, stage: stage, now: now, options: .init(labels: true, activity: demo.activity))
      }.frame(width: size.width, height: size.height)
      NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
        let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        r.scale = 2
        if let img = r.cgImage {
          try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
      }
    }
    exit(0)
  }
}
