import AppKit
import InboxCore
import InboxUI
import SwiftUI

// A day of the Network view as a video: --render-network-day <YYYY-MM-DD> <out.mp4> [--speed 60] [--idle 2]
// [--size 1440x810] [--scramble] [--duration 30] [--from 09:00] [--to 18:00]. Reads that day's engine events from the inbox database (read-only), replays them on a video clock
// (NetworkReplay: active time `speed` times faster, no pause over `idle` seconds) and pipes the frames to ffmpeg, 30 a
// second at 4/3 of the size (1920×1080 by default). The day's clock shows in a corner. Nothing is sent anywhere.
// --duration: the speed found for that length. --from/--to: a part of the day only. A link carries at most one light
// every 0.3 s each way, so a fast replay stays readable. --scramble: the inbox's texts (tickets, agents, repos) as if encrypted, the app's own words kept, to show it outside.
enum NetworkDayRender {
  struct Failure: Error, CustomStringConvertible { var description: String }

  @MainActor static func run(_ args: [String]) {
    do {
      guard let i = args.firstIndex(of: "--render-network-day"), args.indices.contains(i + 2) else {
        throw Failure(description: "usage: --render-network-day <YYYY-MM-DD> <out.mp4> [--speed 60] [--idle 2] [--size 1440x810] [--scramble] [--duration 30] [--from 09:00] [--to 18:00]")
      }
      func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
      let speed = option("--speed").flatMap(Double.init) ?? 60
      let idle = option("--idle").flatMap(Double.init) ?? 2
      let dims = (option("--size") ?? "1440x810").split(separator: "x").compactMap { Double($0) }
      let size = dims.count == 2 ? CGSize(width: dims[0], height: dims[1]) : CGSize(width: 1440, height: 810)
      try render(day: args[i + 1], to: args[i + 2], speed: speed, idle: idle, size: size, scramble: args.contains("--scramble"),
                 fit: option("--duration").flatMap(Double.init), from: option("--from"), until: option("--to"))
      exit(0)
    } catch {
      FileHandle.standardError.write(Data("render-network-day: \(error)\n".utf8))
      exit(1)
    }
  }

  // MARK: the day, from the inbox database

  struct EventRow: Decodable { var agent_id: Int; var seq: Int; var type: String; var data: String; var at: String }
  struct AgentRow: Decodable { var id: Int; var topic_id: Int?; var kind: String; var started_at: String; var cwd: String?; var parent_id: Int?; var status0: String? }
  struct TopicRow: Decodable { var id: Int; var title: String?; var created_at: String }
  struct PRRow: Decodable { var topic_id: Int; var number: Int; var url: String; var created_at: String }

  static func query<T: Decodable>(_ db: String, _ sql: String) throws -> [T] {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    p.arguments = ["-readonly", "-json", db, sql]
    p.standardOutput = out
    p.standardError = err
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
      throw Failure(description: "sqlite3: " + (String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""))
    }
    return data.isEmpty ? [] : try JSONDecoder().decode([T].self, from: data)
  }

  static func seconds(_ iso: String) -> Double? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return (f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso))?.timeIntervalSince1970
  }

  static func load(day: String, db: String, speed: Double, idle: Double, fit: Double? = nil, from: String? = nil, until: String? = nil) throws -> NetworkReplay {
    let parse = DateFormatter()
    parse.dateFormat = "yyyy-MM-dd"
    parse.timeZone = .current
    guard let midnight = parse.date(from: day), let next = Calendar.current.date(byAdding: .day, value: 1, to: midnight) else {
      throw Failure(description: "not a day: \(day) (YYYY-MM-DD)")
    }
    // An hour of that day, "09:00" or "9h": midnight plus it.
    func hour(_ s: String?) throws -> Date? {
      guard let s else { return nil }
      let parts = s.split(whereSeparator: { $0 == ":" || $0 == "h" }).map { Int($0) }
      guard let h = parts.first ?? nil, (0...24).contains(h) else { throw Failure(description: "not an hour: \(s) (HH:MM)") }
      let m = parts.count > 1 ? parts[1] ?? 0 : 0
      return midnight.addingTimeInterval(Double(h * 3600 + m * 60))
    }
    let start = try hour(from) ?? midnight, end = try hour(until) ?? next
    guard start < end else { throw Failure(description: "--from must come before --to") }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let (s, e) = (iso.string(from: start), iso.string(from: end)) // stored the same way: they compare as text
    let events: [EventRow] = try query(db, "SELECT agent_id, seq, type, data, at FROM agent_events WHERE at >= '\(s)' AND at < '\(e)' ORDER BY at, agent_id, seq")
    guard !events.isEmpty else { throw Failure(description: "no agent event on \(day)") }
    // Each agent as it stood when the day began: its last status before it, else at rest.
    let agents: [AgentRow] = try query(db, """
      SELECT a.id, a.topic_id, a.kind, a.started_at, a.cwd, a.parent_id,
        (SELECT json_extract(x.data, '$.status') FROM agent_events x WHERE x.agent_id = a.id AND x.type = 'status' AND x.at < '\(s)'
         ORDER BY x.seq DESC LIMIT 1) AS status0
      FROM agents a WHERE a.started_at < '\(e)'
      """)
    let topicRows: [TopicRow] = try query(db, "SELECT id, title, created_at FROM topics")
    let prRows: [PRRow] = try query(db, "SELECT topic_id, number, url, created_at FROM prs")
    let prs = Dictionary(grouping: prRows, by: \.topic_id)
    // Every ticket open for the day: today's state would hide the agents of the tickets closed since.
    let topics = topicRows.map { t in
      Topic(id: t.id, title: t.title ?? "", state: "doing", prs: (prs[t.id] ?? []).map { PR(number: $0.number, url: $0.url) })
    }

    var moments: [(at: Double, moment: NetworkReplay.Moment)] = []
    for r in events {
      guard let t = seconds(r.at), let data = try? JSONDecoder().decode(JSONValue.self, from: Data(r.data.utf8)) else { continue }
      moments.append((t, .event(EngineEvent(agentId: r.agent_id, seq: r.seq, type: r.type, data: data, at: r.at))))
    }
    let (from, to) = (start.timeIntervalSince1970, end.timeIntervalSince1970)
    for t in topicRows {
      if let at = seconds(t.created_at), at >= from, at < to {
        moments.append((at, .signal(NetSignal(from: NetworkBuild.notion, to: NetworkBuild.inbox, what: tr("nouveau ticket #%d", t.id)))))
      }
    }
    for p in prRows {
      if let at = seconds(p.created_at), at >= from, at < to {
        moments.append((at, .signal(NetSignal(from: NetworkBuild.github, to: NetworkBuild.inbox, tone: .success, what: "PR #\(p.number)"))))
      }
    }
    let replayAgents = agents.map {
      ReplayAgent(id: $0.id, topicId: $0.topic_id, kind: $0.kind, startedAt: $0.started_at, cwd: $0.cwd, parentId: $0.parent_id, status: $0.status0 ?? "input")
    }
    return NetworkReplay(moments: moments, agents: replayAgents, topics: topics, speed: speed, idle: idle, fit: fit)
  }

  // MARK: the video

  @MainActor static func render(day: String, to out: String, speed: Double, idle: Double, size: CGSize, scramble: Bool = false, fit: Double? = nil, from: String? = nil, until: String? = nil) throws {
    let db = NSHomeDirectory() + "/.notion-inbox/inbox.db"
    var replay = try load(day: day, db: db, speed: speed, idle: idle, fit: fit, from: from, until: until)
    let scale = 4.0 / 3, fps = 30, steps = 60 // the stage moves 60 times a second, a frame every other step
    let (w, h) = (Int(size.width * scale), Int(size.height * scale))
    let total = Int((replay.duration * Double(steps)).rounded(.up))
    FileHandle.standardError.write(Data("\(day): \(replay.moments.count) moments → \(String(format: "%.0f", replay.duration)) s of video at ×\(Int(replay.speed)), \(total / 2) frames\n".utf8))

    let ffmpeg = Process(), input = Pipe()
    ffmpeg.executableURL = URL(fileURLWithPath: ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/env")
    ffmpeg.arguments = (ffmpeg.executableURL?.path == "/usr/bin/env" ? ["ffmpeg"] : []) + [
      "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(w)x\(h)", "-r", "\(fps)", "-i", "-",
      "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out,
    ]
    ffmpeg.standardInput = input
    try ffmpeg.run()

    NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    let stage = NetworkStage()
    stage.size = size
    stage.reduceMotion = false
    let t0 = 800_000_000.0
    var shownGraph = NetGraph()
    var lastLight: [String: Double] = [:] // per link and way, its last light: one every 0.3 s at most
    func light(_ s: NetSignal) -> Bool {
      let key = s.from + ">" + s.to
      let now = NetworkStage.clock()
      if let t = lastLight[key], now - t < 0.3 { return false }
      lastLight[key] = now
      return true
    }
    let clock = DateFormatter()
    clock.locale = L10n.locale
    clock.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
    let hour = DateFormatter()
    hour.dateFormat = "HH:mm"
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!

    for f in 0...total {
      let v = Double(f) / Double(steps)
      let now = t0 + v
      NetworkStage.virtualNow = now
      let due = replay.advance(to: v)
      func graph() -> NetGraph {
        let g = NetworkPage.withSubs(NetworkBuild.graph(topics: replay.topics, agents: Array(replay.agents.values).sorted { $0.id < $1.id },
                                                        waiting: replay.waiting, resting: false), stage)
        return scramble ? Scramble.graph(g) : g
      }
      let g = graph()
      if g != shownGraph { stage.set(g); shownGraph = g }
      for m in due {
        switch m {
        case .signal(let s): if light(s) { stage.send(s) }
        case .event(let e):
          let a = replay.agents[e.agentId]
          let topic = a?.topicId.flatMap { t in replay.topics.first { $0.id == t } }
          var fx = NetworkSignals.effect(e, agent: a, repo: NetworkBuild.repo(cwd: a?.cwd, prURL: topic?.prs.first?.url))
          fx.signals = fx.signals.filter(light)
          NetworkPage.apply(fx, agentId: e.agentId, stage: stage) { let g = graph(); shownGraph = g; return g }
        }
      }
      stage.step(now)
      guard f % (steps / fps) == 0 else { continue }

      let date = replay.date(at: v)
      let activity = Dictionary(uniqueKeysWithValues: replay.activity.map { kv -> (String, AgentActivity) in
        var a = kv.value
        if scramble { for j in a.subagents.indices { a.subagents[j].description = Scramble.text(a.subagents[j].description) } }
        return ("agent:\(kv.key)", a)
      })
      let view = Canvas(rendersAsynchronously: false) { c, sz in
        c.fill(Path(CGRect(origin: .zero, size: sz)), with: .color(Ink.side))
        NetworkCanvas.draw(&c, size: sz, stage: stage, now: now, options: .init(labels: true, activity: activity, stepNow: date))
        c.draw(Text(hour.string(from: date)).font(.system(size: 30, weight: .semibold).monospacedDigit()).foregroundColor(Ink.text),
               at: CGPoint(x: 32, y: 26), anchor: .topLeading)
        c.draw(Text(clock.string(from: date)).font(.system(size: 13)).foregroundColor(Ink.muted), at: CGPoint(x: 33, y: 66), anchor: .topLeading)
      }.frame(width: size.width, height: size.height)
      var frame: CGImage?
      NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
        let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        r.scale = scale
        frame = r.cgImage
      }
      guard let img = frame else { continue }
      ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
      input.fileHandleForWriting.write(Data(bytes: ctx.data!, count: w * h * 4))
      if f % (steps * 10) == 0 { FileHandle.standardError.write(Data("  \(Int(v)) s / \(Int(replay.duration)) s\n".utf8)) }
    }
    try input.fileHandleForWriting.close()
    ffmpeg.waitUntilExit()
    guard ffmpeg.terminationStatus == 0 else { throw Failure(description: "ffmpeg failed (\(ffmpeg.terminationStatus))") }
    FileHandle.standardError.write(Data("→ \(out)\n".utf8))
  }
}
