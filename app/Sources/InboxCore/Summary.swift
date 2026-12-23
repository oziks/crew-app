import Foundation

// A ticket's summary from the engine (engine/summary.mjs): what it asks and where it stands, and what changed since
// the user last looked. Shared by the IDE and the panel, so both show the same words.
public struct TopicSummary: Decodable, Equatable, Sendable {
  public var summary: String?
  public var since: String?
  public var at: String?
  public var pending: Bool

  public init(summary: String?, since: String?, at: String? = nil, pending: Bool) {
    self.summary = summary; self.since = since; self.at = at; self.pending = pending
  }
}

public enum Summaries {
  struct Config: Decodable { var port: Int; var token: String }

  static var configPath: String {
    ProcessInfo.processInfo.environment["ENGINE_CONFIG"] ?? NSHomeDirectory() + "/.notion-inbox/engine.json"
  }

  public static func fetch(_ topic: Int) async throws -> TopicSummary {
    guard let data = FileManager.default.contents(atPath: configPath) else { throw URLError(.cannotConnectToHost) }
    let c = try JSONDecoder().decode(Config.self, from: data)
    var r = URLRequest(url: URL(string: "http://127.0.0.1:\(c.port)/topics/\(topic)/summary")!)
    r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
    let (body, res) = try await URLSession.shared.data(for: r)
    guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try JSONDecoder().decode(TopicSummary.self, from: body)
  }

  // The summary as it comes: the cached one at once, then the new one while the engine writes it (up to a minute).
  public static func watch(_ topic: Int) -> AsyncStream<TopicSummary> {
    AsyncStream { continuation in
      let task = Task {
        for _ in 0..<30 {
          guard let s = try? await fetch(topic) else { break }
          continuation.yield(s)
          if !s.pending { break }
          try? await Task.sleep(for: .seconds(2))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

// One line of a ticket's history: a Notion event, or an agent's start or status. The panel's activity and the IDE's
// ticket tab read the same list.
public struct Activity: Identifiable, Equatable {
  public var id: String
  public var date: Date?
  public var kind: String
  public var headline: String
  public var body: String?
  public var agent: Agent?

  public init(id: String, date: Date?, kind: String, headline: String, body: String? = nil, agent: Agent? = nil) {
    (self.id, self.date, self.kind, self.headline, self.body, self.agent) = (id, date, kind, headline, body, agent)
  }

  // The words of InboxUI's RankLook, lowercased, for a headline.
  public static func rankLabel(_ rank: Int) -> String {
    switch rank { case 5: return AgentState.needsOk.label; case 4: return AgentState.failed.label; case 3: return AgentState.working.label; case 2: return AgentState.open.label; default: return AgentState.paused.label }
  }

  // agents: false leaves the agents out (the IDE's ticket tab lists them on their own).
  public static func of(_ t: Topic, limit: Int? = nil, agents: Bool = true) -> [Activity] {
    var out = t.entries.enumerated().map { i, e in
      Activity(id: "e\(i)", date: e.date, kind: e.kind, headline: e.headline, body: e.body)
    }
    for a in t.agents where agents {
      out.append(Activity(id: "a\(a.id)", date: Clock.parse(a.statusAt) ?? Clock.parse(a.startedAt), kind: "agent",
                          headline: tr("Agent %@ · %@", a.name, rankLabel(a.rank)) + (a.parentName.map { tr(" · piloté par « %@ »", $0) } ?? ""), agent: a))
    }
    let sorted = out.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    return limit.map { Array(sorted.prefix($0)) } ?? sorted
  }
}
