import Foundation

// Crew's Network view, its model: what the graph holds (built from the inbox and the engine's agents), where each node
// sits (a force layout that keeps what it placed), and the signals real events send along its links. No drawing here.

public struct NetNode: Identifiable, Equatable, Sendable {
  public enum Kind: Int, Sendable, Comparable {
    case inbox, service, repo, pilot, agent, subagent, task
    public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
  }
  public enum State: Sendable, Equatable { case idle, working, waiting, failed, done }

  public var id: String
  public var kind: Kind
  public var label: String
  public var detail: String = "" // the line under the label when zoomed in: an agent's Suite, a ticket's title
  public var parent: String? // where it emerges from and stays near
  public var state: State = .idle
  public var agentId: Int?
  public var topicId: Int?

  public init(id: String, kind: Kind, label: String, detail: String = "", parent: String? = nil, state: State = .idle, agentId: Int? = nil, topicId: Int? = nil) {
    (self.id, self.kind, self.label, self.detail, self.parent, self.state, self.agentId, self.topicId) = (id, kind, label, detail, parent, state, agentId, topicId)
  }

  // Its size on screen at zoom 1, in points: the inbox weighs most, a ticket least.
  public var radius: Double {
    switch kind {
    case .inbox: return 22
    case .service: return 16
    case .repo: return 9
    case .pilot: return 10
    case .agent: return 8
    case .subagent: return 4.5
    case .task: return 3
    }
  }
}

public struct NetEdge: Identifiable, Equatable, Hashable, Sendable {
  public var a: String
  public var b: String
  public var id: String { a < b ? a + "~" + b : b + "~" + a }
  public init(_ a: String, _ b: String) { (self.a, self.b) = (a, b) }
}

public struct NetGraph: Equatable, Sendable {
  public var nodes: [NetNode] = []
  public var edges: [NetEdge] = []
  public init(nodes: [NetNode] = [], edges: [NetEdge] = []) { (self.nodes, self.edges) = (nodes, edges) }
  public func node(_ id: String) -> NetNode? { nodes.first { $0.id == id } }
  public func neighbours(_ id: String) -> Set<String> {
    Set(edges.compactMap { $0.a == id ? $0.b : $0.b == id ? $0.a : nil })
  }
}

// A signal travelling a link: what happened, in which direction, and its tone (the app's state colors only).
public struct NetSignal: Equatable, Sendable {
  public enum Tone: Sendable, Equatable { case plain, accent, success, warning, danger }
  public var from: String
  public var to: String
  public var tone: Tone
  public var what: String // shown when the link is inspected: "git push", "PR #24471", "nouveau ticket"
  public init(from: String, to: String, tone: Tone = .plain, what: String) { (self.from, self.to, self.tone, self.what) = (from, to, tone, what) }
}

// What a node does at once, beside a signal: wakes, asks, fails, finishes, is born.
public enum NetMark: Equatable, Sendable { case born, wave, ask, fail }

public enum NetworkBuild {
  public static let inbox = "inbox", notion = "svc:notion", github = "svc:github"

  // The repo an agent works in: its PR's repo, else its folder (a ticket's worktree is the configured repo's).
  public static func repo(cwd: String?, prURL: String? = nil, defaultRepo: String = CrewConfig.repoName ?? "repo") -> String? {
    if let u = prURL, u.contains("github.com"), let r = u.split(separator: "/").dropFirst(3).first { return String(r) } // https:, github.com, org, repo
    guard let cwd, !cwd.isEmpty else { return nil }
    if cwd.contains("/.notion-inbox/") { return nil } // the assistant's own folder: no repo
    if cwd.contains("/worktree/") { return defaultRepo }
    return cwd.split(separator: "/").last.map(String.init)
  }

  // "input" is an agent at rest (its turn done, a message from the user would wake it): only a request or a card makes it
  // wait on them (waiting).
  public static func state(_ status: String, waiting: Bool) -> NetNode.State {
    if waiting { return .waiting }
    switch status {
    case "working", "preparing": return .working
    case "failed": return .failed
    case "ended": return .done
    default: return .idle
    }
  }

  // The graph of what is alive: the inbox, Notion and GitHub, every agent not ended (a pilot and its children, the
  // assistant), the repo each works in, and their tickets. secondary: also the open tickets without an agent.
  // At work now: working or preparing, waiting on the user, failed. The others rest (their conversation stays open).
  public static func active(_ a: EngineAgent, waiting: Set<Int>) -> Bool {
    ["working", "preparing", "failed"].contains(a.status) || waiting.contains(a.id)
  }

  // resting: also the agents at rest (a pilot shows when one of its children does).
  // Never shown: an archived pilot or conversation (ended), an agent whose ticket is closed or gone from the inbox, one
  // whose tab the user closed (hidden).
  public static func graph(topics: [Topic], agents: [EngineAgent], waiting: Set<Int> = [], secondary: Bool = false, resting: Bool = true, hidden: Set<Int> = []) -> NetGraph {
    var g = NetGraph()
    var seen = Set<String>()
    func add(_ n: NetNode) { if seen.insert(n.id).inserted { g.nodes.append(n) } }
    func link(_ a: String, _ b: String) { let e = NetEdge(a, b); if !g.edges.contains(e) { g.edges.append(e) } }

    add(NetNode(id: inbox, kind: .inbox, label: "Crew"))
    add(NetNode(id: notion, kind: .service, label: "Notion", parent: inbox)); link(notion, inbox)
    add(NetNode(id: github, kind: .service, label: "GitHub", parent: inbox)); link(github, inbox)

    let open = agents.filter { a in
      a.status != "ended" && !hidden.contains(a.id) && a.topicId.map { t in topics.contains { $0.id == t && !$0.closed } } ?? true
    }
    let busy = Set(open.filter { active($0, waiting: waiting) }.map(\.id))
    let parents = Set(open.filter { busy.contains($0.id) }.compactMap(\.parentId))
    let live = resting ? open : open.filter { busy.contains($0.id) || parents.contains($0.id) }
    let byTopic = Dictionary(grouping: topics.filter { !$0.closed }, by: \.id).compactMapValues(\.first)
    // Pilots first: their children hang from them.
    for a in live.sorted(by: { ($0.kind == "pilot" ? 0 : 1, $0.id) < ($1.kind == "pilot" ? 0 : 1, $1.id) }) {
      let id = "agent:\(a.id)"
      let parent = a.parentId.map { "agent:\($0)" }.flatMap { p in seen.contains(p) ? p : nil } ?? inbox
      let kind: NetNode.Kind = a.kind == "pilot" ? .pilot : .agent
      let topic = a.topicId.flatMap { byTopic[$0] }
      let named = a.title ?? a.label ?? "Agent"
      let label = a.kind == "assistant" ? "Crew · " + (a.title ?? tr("conversation")) : a.kind == "pilot" ? (a.pilot?.name ?? a.title ?? tr("Pilote"))
        : a.topicId.map { t in "#\(t) " + (topic?.bareTitle ?? "") } ?? named
      add(NetNode(id: id, kind: kind, label: label, detail: a.suite ?? topic?.bareTitle ?? "", parent: parent,
                  state: state(a.status, waiting: waiting.contains(a.id)), agentId: a.id, topicId: a.topicId))
      link(id, parent)
      // Its ticket is in its own name: no satellite for it.
      if let t = topic { seen.insert("task:\(t.id)") }
      if let r = repo(cwd: a.cwd, prURL: topic?.prs.first?.url) {
        let rid = "repo:\(r)"
        add(NetNode(id: rid, kind: .repo, label: r, parent: github))
        link(rid, github)
        link(id, rid)
      }
    }
    if secondary {
      for t in topics where !t.closed && !seen.contains("task:\(t.id)") {
        add(NetNode(id: "task:\(t.id)", kind: .task, label: "#\(t.id)", detail: t.bareTitle, parent: inbox, topicId: t.id))
        link("task:\(t.id)", inbox)
      }
    }
    return g
  }
}

// The layout: a small force simulation (links pull to their length, nodes push apart, the inbox stays at the center).
// What is placed stays: a new node starts next to its parent and only it moves much; the others barely adjust, so
// the user keeps their bearings. Deterministic (no randomness): the same graph lands the same way.
public struct NetLayout: Sendable {
  public var positions: [String: SIMD2<Double>] = [:]
  public var pinned: Set<String> = [] // dragged by the user: they stay where the user put them
  public init() {}

  static func room(_ k: NetNode.Kind) -> Double {
    switch k {
    case .inbox: return 70
    case .pilot, .agent: return 78 // their name and step under them, two short lines
    case .service: return 40
    case .repo: return 32
    case .subagent, .task: return 10
    }
  }

  static func length(_ a: NetNode.Kind, _ b: NetNode.Kind) -> Double {
    switch (min(a, b), max(a, b)) {
    case (.inbox, .service): return 135
    case (.inbox, .pilot): return 190
    case (.inbox, .agent): return 180
    case (.inbox, .task): return 120
    case (.service, .repo): return 75
    case (.pilot, .agent): return 120
    case (.repo, _): return 150
    case (_, .task): return 34
    case (_, .subagent): return 30
    default: return 120
    }
  }

  // Places what is new, then settles: `steps` rounds, new nodes moving fully, placed ones at a fraction.
  public mutating func update(_ g: NetGraph, steps: Int = 220) {
    let ids = Set(g.nodes.map(\.id))
    positions = positions.filter { ids.contains($0.key) }
    let firstPlacement = positions.isEmpty
    var fresh = Set<String>()
    for (i, n) in g.nodes.enumerated() where positions[n.id] == nil {
      fresh.insert(n.id)
      if n.kind == .inbox { positions[n.id] = .zero; continue }
      let p = n.parent.flatMap { positions[$0] } ?? .zero
      // A golden-angle spiral around the parent: siblings fan out, never on top of one another.
      let angle = Double(i) * 2.399963 + Double(n.kind.rawValue)
      let r = Self.length(n.kind, g.node(n.parent ?? "")?.kind ?? .inbox) * 0.6
      positions[n.id] = p + SIMD2(cos(angle), sin(angle)) * r
    }
    guard !fresh.isEmpty || steps > 0 else { return }
    let kinds = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.id, $0.kind) })
    let all = g.nodes.map(\.id)
    for step in 0..<steps {
      let heat = 1 - Double(step) / Double(steps)
      var force: [String: SIMD2<Double>] = [:]
      // Repulsion, stronger for heavy nodes.
      for i in 0..<all.count {
        for j in (i + 1)..<all.count {
          let a = all[i], b = all[j]
          guard let pa = positions[a], let pb = positions[b] else { continue }
          var d = pa - pb
          var l2 = (d * d).sum()
          if l2 < 0.01 { d = SIMD2(Double(i - j), 1); l2 = (d * d).sum() }
          let light = kinds[a] == .task || kinds[b] == .task || kinds[a] == .subagent || kinds[b] == .subagent
          let mass = light ? 600.0 : 4600.0
          let l = l2.squareRoot()
          var f = d / l * min(mass / l2, 40)
          // Never on top of each other: a hard push inside their radii and a margin.
          let room = Self.room(kinds[a] ?? .task) + Self.room(kinds[b] ?? .task)
          if l < room { f += d / l * (room - l) * 0.5 }
          force[a, default: .zero] += f
          force[b, default: .zero] -= f
        }
      }
      // Springs.
      for e in g.edges {
        guard let pa = positions[e.a], let pb = positions[e.b], let ka = kinds[e.a], let kb = kinds[e.b] else { continue }
        let d = pb - pa
        let l = max((d * d).sum().squareRoot(), 0.01)
        let f = d / l * (l - Self.length(ka, kb)) * 0.06
        force[e.a, default: .zero] += f
        force[e.b, default: .zero] -= f
      }
      // A pull to the center keeps the network round around the inbox, the far ones most.
      for id in all where id != NetworkBuild.inbox {
        guard let p = positions[id] else { continue }
        force[id, default: .zero] -= p * 0.009
      }
      for id in all where id != NetworkBuild.inbox && !pinned.contains(id) {
        // The first time, all settle; afterwards the new ones do, the placed ones only make room.
        let mobility = firstPlacement || fresh.contains(id) ? 1.0 : 0.05
        var f = force[id] ?? .zero
        let n = (f * f).sum().squareRoot()
        if n > 12 { f = f / n * 12 }
        positions[id]! += f * heat * mobility
      }
    }
    positions[NetworkBuild.inbox] = .zero
  }

  // The bounds of everything placed, for fit-to-screen.
  public var bounds: (min: SIMD2<Double>, max: SIMD2<Double>) {
    let ps = Array(positions.values)
    guard let f = ps.first else { return (.zero, .zero) }
    return ps.reduce((f, f)) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
  }
}

// A real engine event → what the Network view shows: lights along links, marks on nodes, a sub-agent born or gone.
// Only what happened: nothing is shown for an event it cannot place.
public struct NetEffect: Equatable, Sendable {
  public var signals: [NetSignal] = []
  public var marks: [Mark] = []
  public var spawn: Spawn? // a sub-agent (Agent tool) starting under its agent
  public var end: String? // the sub-agent whose call returned
  public struct Mark: Equatable, Sendable {
    public var node: String; public var mark: NetMark
    public init(node: String, mark: NetMark) { (self.node, self.mark) = (node, mark) }
  }
  public struct Spawn: Equatable, Sendable {
    public var id: String; public var parent: String; public var label: String
    public init(id: String, parent: String, label: String) { (self.id, self.parent, self.label) = (id, parent, label) }
  }
  public init() {}
}

public enum NetworkSignals {
  public static func effect(_ e: EngineEvent, agent: EngineAgent?, repo: String?) -> NetEffect {
    var fx = NetEffect()
    let me = "agent:\(e.agentId)"
    let repoNode = repo.map { "repo:" + $0 }
    func send(_ from: String, _ to: String, _ tone: NetSignal.Tone = .plain, _ what: String) { fx.signals.append(NetSignal(from: from, to: to, tone: tone, what: what)) }
    switch e.type {
    case "tool":
      let name = e.data["name"]?.string ?? ""
      let input = e.data["input"]
      let command = input?["command"]?.string ?? ""
      if name == "Agent" || name == "Task", let id = e.data["id"]?.string {
        let label = input?["subagent_type"]?.string.map { $0 == "general-purpose" ? "Agent" : $0 } ?? "Agent"
        fx.spawn = NetEffect.Spawn(id: "sub:" + id, parent: me, label: label)
        send(me, "sub:" + id, .accent, tr("délégué : %@", input?["description"]?.string ?? label))
      } else if name == "Bash", command.contains("gh pr create") {
        send(me, NetworkBuild.github, .success, tr("PR créée"))
      } else if name == "Bash", command.contains("git push") {
        if let r = repoNode { send(me, r, .plain, "git push") }
        send(me, NetworkBuild.github, .success, "git push")
      } else if name == "Bash", command.hasPrefix("gh ") || command.contains(" gh ") {
        send(me, NetworkBuild.github, .plain, "gh")
      } else if ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(name) || (name == "Bash" && command.hasPrefix("git ")) {
        if let r = repoNode { send(me, r, .plain, name == "Bash" ? String(command.prefix(40)) : tr("édition")) }
      } else if ["Read", "Grep", "Glob"].contains(name) {
        if let r = repoNode { send(r, me, .plain, tr("lecture")) }
      } else if name.hasPrefix("mcp__notion") || name.hasPrefix("mcp__claude_ai_Notion") {
        let write = name.contains("update") || name.contains("create") || name.contains("comment")
        write ? send(me, NetworkBuild.notion, .plain, tr("écrit dans Notion")) : send(NetworkBuild.notion, me, .plain, tr("lit Notion"))
      } else if name == "mcp__pilot__message_agent" || name == "mcp__pilot__start_agent", let child = (input?["agent_id"] ?? input?["agentId"])?.number.map(Int.init) {
        send(me, "agent:\(child)", .accent, name.hasSuffix("start_agent") ? tr("lancé") : tr("consigne"))
      } else if name == "mcp__crew__propose" || name == "mcp__assistant__propose_actions" {
        send(me, NetworkBuild.inbox, .warning, tr("carte"))
      }
    case "tool_result":
      if let id = e.data["toolUseId"]?.string ?? e.data["tool_use_id"]?.string { fx.end = "sub:" + id }
    case "permission", "proposal":
      send(me, NetworkBuild.inbox, .warning, e.type == "permission" ? tr("demande : %@", e.data["tool"]?.string ?? "") : tr("carte"))
    case "answer", "proposal_answer":
      send(NetworkBuild.inbox, me, .accent, tr("ta réponse"))
    case "user":
      send(NetworkBuild.inbox, me, .accent, tr("message"))
    case "child":
      if let c = (e.data["agentId"] ?? e.data["agent_id"])?.number.map(Int.init) { send("agent:\(c)", me, .plain, tr("tour fini")) }
    case "notion":
      send(me, NetworkBuild.notion, .plain, tr("statut : %@", e.data["status"]?.string ?? ""))
    case "result":
      fx.marks.append(.init(node: me, mark: .wave))
    case "error":
      fx.marks.append(.init(node: me, mark: .fail))
    default: break
    }
    _ = agent
    return fx
  }
}
