import Foundation
import InboxCore

// The Network view's demo: a made-up team (6 agents and a pilot, 3 repos, 12 tickets, Notion and GitHub) that builds up,
// then works: reads and writes in its repos, delegates to sub-agents, asks, fails, opens PRs, finishes tickets. Its
// events never leave this file: they go to the stage only, never to the model or the engine. Seeded: the same run each
// time, so a recording can be shot again.
@MainActor
final class NetworkDemo {
  private var nodes: [NetNode] = []
  private var edges: [NetEdge] = []
  private var queue: [(at: Double, run: (NetworkStage) -> Void)] = []
  private var t0: Double?
  private var next = 0.0
  private var rng = SplitMix(seed: 0xC0FFEE)
  private var subs = 0
  private var prNumber = 1204
  private var ticket = 170
  // What each demo agent does right now, as the engine's live activity says it: thinking, a tool, writing.
  var activity: [String: AgentActivity] = [:]

  private let inbox = NetworkBuild.inbox, notion = NetworkBuild.notion, github = NetworkBuild.github
  private let agents: [(id: String, label: String, task: Int, title: String, repo: String, parent: String?)] = [
    ("agent:1", "#165", 165, "Recherche contacts en erreur", "web-app", "agent:p"),
    ("agent:2", "#146", 146, "Export perd les colonnes", "web-app", "agent:p"),
    ("agent:3", "#101", 101, "Doc fuseaux horaires", "docs", "agent:p"),
    ("agent:4", "#138", 138, "Crew : barre des menus", "crew", nil),
    ("agent:5", "#99", 99, "Analyse backfill contacts", "web-app", nil),
    ("agent:6", "Assistant", 0, "Ta journée", "", nil),
  ]

  func tick(_ now: Double, stage: NetworkStage) {
    if t0 == nil { t0 = now; build(now) }
    let due = queue.filter { $0.at <= now }
    queue.removeAll { $0.at <= now }
    for d in due { d.run(stage) }
    // Each working agent changes step every few seconds.
    for a in agents where state(a.id) == .working {
      if activity[a.id] == nil || rng.unit() < 0.006 { activity[a.id] = step(now) }
    }
    for id in activity.keys where state(id) != .working && !id.hasPrefix("agent:p") { activity[id] = nil }
    if let p = nodes.first(where: { $0.id == "agent:p" }), p.state == .working, activity["agent:p"] == nil { activity["agent:p"] = step(now) }
    if now - t0! > 13, now >= next {
      activity(now)
      next = now + 0.22 + rng.unit() * 0.75
    }
  }

  private func step(_ now: Double) -> AgentActivity? {
    let since = ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: now - rng.unit() * 40))
    let pick: (String, String?) = [("thinking", nil), ("thinking", nil), ("tool", "Bash"), ("tool", "Read"), ("tool", "Edit"), ("writing", nil), ("tool", "Agent")][Int(rng.unit() * 7) % 7]
    var subs = ""
    if pick.1 == "Agent" { subs = #","subagents":[{"id":"s","type":"Explore","description":"Trouver l’appel à searchContacts"}]"# }
    let json = #"{"state":""# + pick.0 + #"","since":""# + since + #"""# + (pick.1.map { #","tool":""# + $0 + #"""# } ?? "") + subs + "}"
    return (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))).flatMap(AgentActivity.init)
  }

  // MARK: the graph it keeps

  private func publish(_ s: NetworkStage) { s.set(NetGraph(nodes: nodes, edges: edges)) }
  private func add(_ n: NetNode, link to: [String] = []) {
    if !nodes.contains(where: { $0.id == n.id }) { nodes.append(n) }
    for b in to where !edges.contains(NetEdge(n.id, b)) { edges.append(NetEdge(n.id, b)) }
  }
  private func remove(_ id: String) {
    nodes.removeAll { $0.id == id }
    edges.removeAll { $0.a == id || $0.b == id }
  }
  private func setState(_ id: String, _ s: NetNode.State) {
    if let i = nodes.firstIndex(where: { $0.id == id }) { nodes[i].state = s }
  }
  private func state(_ id: String) -> NetNode.State? { nodes.first { $0.id == id }?.state }
  private func at(_ t: Double, _ run: @escaping (NetworkStage) -> Void) { queue.append((t, run)) }

  // MARK: the build-up: the hub, its services, the repos, then each agent arriving with its ticket

  private func build(_ now: Double) {
    at(now) { [self] s in
      add(NetNode(id: inbox, kind: .inbox, label: "Crew"))
      add(NetNode(id: notion, kind: .service, label: "Notion", parent: inbox), link: [inbox])
      add(NetNode(id: github, kind: .service, label: "GitHub", parent: inbox), link: [inbox])
      publish(s)
    }
    for (i, r) in ["web-app", "docs", "crew"].enumerated() {
      at(now + 0.8 + Double(i) * 0.35) { [self] s in
        add(NetNode(id: "repo:" + r, kind: .repo, label: r, parent: github), link: [github])
        publish(s)
      }
    }
    at(now + 2.0) { [self] s in
      add(NetNode(id: "agent:p", kind: .pilot, label: "Fixes Contacts", detail: "3 tickets, 2 en parallèle", parent: inbox, state: .working), link: [inbox])
      publish(s)
      s.send(NetSignal(from: inbox, to: "agent:p", tone: .accent, what: "pilote lancé"))
    }
    for (i, a) in agents.enumerated() {
      let t = now + 3.0 + Double(i) * 1.35
      at(t) { [self] s in
        if a.task > 0 {
          add(NetNode(id: "task:\(a.task)", kind: .task, label: "#\(a.task)", detail: a.title, parent: inbox), link: [inbox])
          publish(s)
          s.send(NetSignal(from: notion, to: inbox, what: "nouveau ticket #\(a.task)"))
        }
      }
      at(t + 0.9) { [self] s in
        let parent = a.parent ?? inbox
        add(NetNode(id: a.id, kind: .agent, label: a.task > 0 ? a.label + " " + a.title : "Crew · " + a.title, detail: a.title, parent: parent, state: .working), link: [parent])
        if a.task > 0 { remove("task:\(a.task)") } // the ticket joins its agent, which bears its name
        if !a.repo.isEmpty { edges.append(NetEdge(a.id, "repo:" + a.repo)) }
        publish(s)
        s.send(NetSignal(from: parent, to: a.id, tone: .accent, what: a.task > 0 ? "#\(a.task) assigné" : "conversation"))
      }
    }
    // The pilot's queue and three tickets not taken yet: 6 + 3 + 3 = 12.
    for (i, n) in [(172, "agent:p"), (174, "agent:p"), (175, "agent:p"), (160, inbox), (158, inbox), (147, inbox)].enumerated() {
      at(now + 11 + Double(i) * 0.3) { [self] s in
        add(NetNode(id: "task:\(n.0)", kind: .task, label: "#\(n.0)", detail: "En attente", parent: n.1), link: [n.1])
        publish(s)
        if n.1 == inbox { s.send(NetSignal(from: notion, to: inbox, what: "nouveau ticket #\(n.0)")) }
      }
    }
  }

  // MARK: the work, once built

  private func activity(_ now: Double) {
    let working = agents.filter { state($0.id) == .working }
    guard let a = working.randomElement(using: &rng) ?? agents.first else { return }
    let roll = rng.unit()
    switch roll {
    case ..<0.30 where !a.repo.isEmpty:
      at(now) { s in s.send(NetSignal(from: a.id, to: "repo:" + a.repo, what: ["git diff", "tests", "édition", "git commit"].randomElement()!)) }
    case ..<0.42 where !a.repo.isEmpty:
      at(now) { s in s.send(NetSignal(from: "repo:" + a.repo, to: a.id, what: "lecture du code")) }
    case ..<0.52:
      let child = agents.filter { $0.parent == "agent:p" }.randomElement(using: &rng)!
      let down = rng.unit() < 0.5
      at(now) { s in s.send(NetSignal(from: down ? "agent:p" : child.id, to: down ? child.id : "agent:p", tone: down ? .accent : .plain, what: down ? "consigne" : "résultat")) }
    case ..<0.60:
      at(now) { [self] s in s.send(NetSignal(from: notion, to: inbox, what: "commentaire Notion")) }
    case ..<0.70 where a.id != "agent:6":
      // A sub-agent: born next to its agent, reads with it a few seconds, then goes.
      subs += 1
      let id = "sub:\(subs)"
      at(now) { [self] s in
        add(NetNode(id: id, kind: .subagent, label: "Explore", parent: a.id, state: .working), link: [a.id])
        publish(s)
        s.send(NetSignal(from: a.id, to: id, tone: .accent, what: "délégué : Explore"))
      }
      let life = 4 + rng.unit() * 4
      for k in 0..<3 where !a.repo.isEmpty {
        at(now + 1 + Double(k) * life / 3) { s in s.send(NetSignal(from: id, to: "repo:" + a.repo, what: "recherche")) }
      }
      at(now + life) { s in s.send(NetSignal(from: id, to: a.id, what: "rapport")) }
      at(now + life + 1.2) { [self] s in remove(id); publish(s) }
    case ..<0.76 where !a.repo.isEmpty:
      prNumber += 1
      let n = prNumber
      at(now) { s in s.send(NetSignal(from: a.id, to: "repo:" + a.repo, what: "git push")) }
      at(now + 1.1) { [self] s in s.send(NetSignal(from: "repo:" + a.repo, to: github, tone: .success, what: "PR #\(n) ouverte")) }
      at(now + 2.4) { [self] s in s.send(NetSignal(from: github, to: inbox, tone: .success, what: "PR #\(n) : CI verte")) }
    case ..<0.80:
      // It needs the user: amber until they answer.
      at(now) { [self] s in setState(a.id, .waiting); publish(s); s.send(NetSignal(from: a.id, to: inbox, tone: .warning, what: "demande : git push")) }
      at(now + 4 + rng.unit() * 3) { [self] s in
        s.send(NetSignal(from: inbox, to: a.id, tone: .accent, what: "autorisé"))
        setState(a.id, .working); publish(s)
      }
    case ..<0.86:
      at(now) { [self] s in setState(a.id, .failed); publish(s); s.send(NetSignal(from: github, to: a.id, tone: .danger, what: "CI rouge")) }
      at(now + 3.2) { [self] s in setState(a.id, .working); publish(s) }
    case ..<0.92 where a.task > 0:
      // Done: its ticket closes in Notion, a new one comes and is handed over.
      ticket += 1
      let n = ticket
      at(now) { [self] s in
        setState(a.id, .done); publish(s)
        s.send(NetSignal(from: inbox, to: notion, tone: .success, what: "#\(a.task) → Done"))
      }
      at(now + 2.2) { [self] s in
        add(NetNode(id: "task:\(n)", kind: .task, label: "#\(n)", detail: "Nouveau ticket", parent: inbox), link: [inbox])
        publish(s)
        s.send(NetSignal(from: notion, to: inbox, what: "nouveau ticket #\(n)"))
      }
      at(now + 3.6) { [self] s in
        remove("task:\(n)")
        setState(a.id, .working); publish(s)
        s.send(NetSignal(from: inbox, to: a.id, tone: .accent, what: "#\(n) assigné"))
      }
    default:
      if a.id == "agent:6" { at(now) { [self] s in s.send(NetSignal(from: a.id, to: notion, what: "recherche Notion")) } }
      else if !a.repo.isEmpty { at(now) { s in s.send(NetSignal(from: a.id, to: "repo:" + a.repo, what: "tests")) } }
    }
  }
}

// A small seeded generator: the demo plays the same way every time.
struct SplitMix: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
