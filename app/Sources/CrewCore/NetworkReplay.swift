import Foundation

// A past day of the Network view, replayed: the engine's events of that day (agent_events) on a video clock. Active
// time runs `speed` times faster, and no pause between two events lasts more than `idle` seconds on screen (a lunch
// break: 2 s). It keeps what the live view gets from the engine: each agent's status, the requests and cards it waits
// on, what it does right now. Drawing and video are the app's (NetworkRender).

public enum ReplayClock {
  // The video time of each real time (seconds, sorted): a gap runs `speed` times faster, at most `idle` seconds.
  public static func times(_ real: [Double], speed: Double, idle: Double) -> [Double] {
    var out: [Double] = []
    out.reserveCapacity(real.count)
    for (i, t) in real.enumerated() {
      out.append(i == 0 ? 0 : out[i - 1] + min(max(t - real[i - 1], 0) / speed, idle))
    }
    return out
  }

  // The speed that makes the day last `duration` seconds of video (pauses still capped at `idle`).
  public static func speed(fitting duration: Double, real: [Double], idle: Double) -> Double {
    var (lo, hi) = (0.01, 1e7) // the video shortens as the speed grows: search it on a log scale
    for _ in 0..<80 {
      let mid = (lo * hi).squareRoot()
      if (times(real, speed: mid, idle: idle).last ?? 0) > duration { lo = mid } else { hi = mid }
    }
    return hi
  }

  // The real time shown at a video time: within a gap, its share of the real gap (a skipped lunch runs the clock fast).
  public static func real(at v: Double, real: [Double], video: [Double]) -> Double {
    guard let first = real.first, let last = real.last else { return 0 }
    guard v > video[0] else { return first }
    guard v < video[video.count - 1] else { return last + (v - video[video.count - 1]) }
    var lo = 0, hi = video.count - 1 // video[lo] <= v < video[hi]
    while hi - lo > 1 { let mid = (lo + hi) / 2; if video[mid] <= v { lo = mid } else { hi = mid } }
    let span = video[hi] - video[lo]
    return span <= 0 ? real[lo] : real[lo] + (v - video[lo]) / span * (real[hi] - real[lo])
  }
}

// An agent as it stood when the day began.
public struct ReplayAgent: Sendable {
  public var id: Int
  public var topicId: Int?
  public var kind: String
  public var startedAt: String
  public var cwd: String?
  public var parentId: Int?
  public var status: String // its last status before the day: "input" (at rest) when it had none
  public init(id: Int, topicId: Int?, kind: String, startedAt: String, cwd: String?, parentId: Int?, status: String) {
    (self.id, self.topicId, self.kind, self.startedAt, self.cwd, self.parentId, self.status) = (id, topicId, kind, startedAt, cwd, parentId, status)
  }
}

public struct NetworkReplay {
  // What happened: an engine event, or a light from outside the engine (a new Notion ticket, a PR opened).
  public enum Moment: Sendable { case event(EngineEvent), signal(NetSignal) }

  public let real: [Double] // each moment's time, seconds since 1970
  public let video: [Double] // the same on the video clock, from 0
  public let moments: [Moment]
  public let topics: [Topic]
  public private(set) var agents: [Int: EngineAgent] = [:]
  public private(set) var pending: [Int: Set<String>] = [:] // per agent, its open requests ("r:") and cards ("p:")
  public private(set) var activity: [Int: AgentActivity] = [:]
  private var cursor = 0

  public var waiting: Set<Int> { Set(pending.filter { !$0.value.isEmpty }.keys) }
  public var duration: Double { (video.last ?? 0) + 3 } // the last lights land
  public var done: Bool { cursor >= moments.count }

  public let speed: Double

  // fit: the video's whole length in seconds (its last lights included), the speed found for it.
  public init(moments: [(at: Double, moment: Moment)], agents: [ReplayAgent], topics: [Topic], speed: Double = 60, idle: Double = 2, fit: Double? = nil) {
    let sorted = moments.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    let times = sorted.map(\.at), pause = max(idle, 0)
    let pace = fit.map { ReplayClock.speed(fitting: max($0 - 3, 1), real: times, idle: pause) } ?? max(speed, 0.001)
    (real, self.speed) = (times, pace)
    video = ReplayClock.times(times, speed: pace, idle: pause)
    self.moments = sorted.map(\.moment)
    self.topics = topics
    for a in agents {
      self.agents[a.id] = EngineAgent(id: a.id, topicId: a.topicId, kind: a.kind, status: a.status, startedAt: a.startedAt,
                                      cwd: a.cwd, lastSeq: 0, pending: [], parentId: a.parentId)
    }
  }

  public func date(at v: Double) -> Date { Date(timeIntervalSince1970: ReplayClock.real(at: v, real: real, video: video)) }

  // Plays every moment due by video time `v`, in order, and returns them for their lights.
  public mutating func advance(to v: Double) -> [Moment] {
    var due: [Moment] = []
    while cursor < moments.count, video[cursor] <= v {
      if case .event(let e) = moments[cursor] { apply(e, at: real[cursor]) }
      due.append(moments[cursor])
      cursor += 1
    }
    return due
  }

  private mutating func apply(_ e: EngineEvent, at t: Double) {
    let id = e.agentId
    let since = Self.iso(t)
    func act(_ state: String, tool: String? = nil, sub: String? = nil) {
      var o: [String: JSONValue] = ["state": .string(state), "since": .string(since)]
      if let tool { o["tool"] = .string(tool) }
      if let sub { o["subagents"] = .array([.object(["id": .string("s"), "type": .string("Agent"), "description": .string(sub)])]) }
      activity[id] = AgentActivity(.object(o))
    }
    switch e.type {
    case "status":
      let s = e.data["status"]?.string ?? "input"
      agents[id]?.status = s
      if s == "working" { if activity[id] == nil { act("thinking") } } else { activity[id] = nil }
      if s == "ended" { pending[id] = nil }
    case "permission":
      if let r = e.data["request_id"]?.string { pending[id, default: []].insert("r:" + r) }
    case "answer":
      if let r = e.data["request_id"]?.string { pending[id]?.remove("r:" + r) }
    case "proposal":
      if let p = e.data["id"]?.string { pending[id, default: []].insert("p:" + p) }
    case "proposal_answer":
      if let p = e.data["proposal_id"]?.string { pending[id]?.remove("p:" + p) }
    case "tool":
      let name = e.data["name"]?.string ?? ""
      act("tool", tool: name, sub: name == "Agent" || name == "Task" ? e.data["input"]?["description"]?.string : nil)
    case "tool_result": act("thinking")
    case "text": act("writing")
    case "pilot_started":
      if let p = e.data["id"]?.number.map(Int.init), let name = e.data["name"]?.string { agents[p]?.title = name }
    default: break
    }
    if agents[id]?.status != "working", e.type != "status" { activity[id] = nil }
  }

  static func iso(_ t: Double) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date(timeIntervalSince1970: t))
  }
}

// Texts from the inbox, as if encrypted, for a video to show outside: each letter and digit another of its kind,
// spaces, punctuation and length kept. The same text always gives the same result (no flicker from frame to frame).
public enum Scramble {
  public static func text(_ s: String) -> String {
    var h: UInt64 = 0xcbf29ce484222325 // FNV-1a of the text: its seed
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    let lower = Array("abcdefghijklmnopqrstuvwxyz"), upper = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), digits = Array("0123456789")
    return String(s.map { c -> Character in
      h ^= h << 13; h ^= h >> 7; h ^= h << 17
      if c.isNumber { return digits[Int(h % 10)] }
      if c.isUppercase { return upper[Int(h % 26)] }
      if c.isLetter { return lower[Int(h % 26)] }
      return c
    })
  }

  // A graph's inbox texts scrambled: tickets, agents, pilots, conversations, repos. Crew, Notion, GitHub and the
  // sub-agents' types (the app's words) stay; a conversation keeps its "Crew · ".
  public static func graph(_ g: NetGraph) -> NetGraph {
    var g = g
    for i in g.nodes.indices where [.agent, .pilot, .task, .repo].contains(g.nodes[i].kind) {
      let label = g.nodes[i].label, crew = "Crew · "
      g.nodes[i].label = label.hasPrefix(crew) ? crew + text(String(label.dropFirst(crew.count))) : text(label)
      g.nodes[i].detail = text(g.nodes[i].detail)
    }
    return g
  }
}
