import Foundation
import InboxCore

// Talks to the IDE engine (engine/server.mjs) on 127.0.0.1, with the token it wrote in ~/.notion-inbox/engine.json
// (ENGINE_CONFIG for another one). Read again on each call: the engine writes a new token when it restarts.
struct EngineClient: Sendable {
  struct Config: Decodable { var port: Int; var token: String }
  struct Failure: LocalizedError { var errorDescription: String? }

  var configPath = ProcessInfo.processInfo.environment["ENGINE_CONFIG"] ?? NSHomeDirectory() + "/.notion-inbox/engine.json"

  private func config() throws -> Config {
    guard let data = FileManager.default.contents(atPath: configPath) else {
      throw Failure(errorDescription: tr("Moteur arrêté : lance engine/service.sh install"))
    }
    return try JSONDecoder().decode(Config.self, from: data)
  }

  private func request(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> URLRequest {
    let c = try config()
    var r = URLRequest(url: URL(string: "http://127.0.0.1:\(c.port)\(path)")!)
    r.httpMethod = method
    r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
    if let body {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    return r
  }

  private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Data {
    let (data, res) = try await URLSession.shared.data(for: request(method, path, body))
    let status = (res as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
      throw Failure(errorDescription: message ?? tr("Moteur : erreur %d", status))
    }
    return data
  }

  func agents() async throws -> [EngineAgent] {
    struct R: Decodable { var agents: [EngineAgent] }
    return try EngineEvent.decoder.decode(R.self, from: await call("GET", "/agents")).agents
  }

  func events(_ agent: Int, after: Int) async throws -> [EngineEvent] {
    struct R: Decodable { var events: [EngineEvent] }
    return try EngineEvent.decoder.decode(R.self, from: await call("GET", "/agents/\(agent)/events?after=\(after)")).events
  }

  // message: a chat's first message, sent by the engine once its worktree is ready.
  func start(topic: Int, kind: String, brief: String? = nil, message: String? = nil) async throws -> Int {
    struct R: Decodable { var id: Int }
    var body: [String: Any] = ["topic_id": topic, "kind": kind]
    if let brief, !brief.isEmpty { body["brief"] = brief }
    if let message, !message.isEmpty { body["message"] = message }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/agents", body)).id
  }

  // The conversation the user last used (made if none); brief: the day's brief, given with their first message of the day.
  func assistant(brief: String) async throws -> Int {
    struct R: Decodable { var id: Int }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/assistant", ["brief": brief])).id
  }
  // then: what the proposing agent does now (a verify, a CI fix), said by Crew with the answer; else it goes on alone.
  func answerProposal(_ agent: Int, _ proposal: String, applied: Bool, then: String? = nil, always: Bool = false) async throws {
    var body: [String: Any] = ["applied": applied]
    if always { body["always"] = true }
    if let then { body["then"] = then }
    _ = try await call("POST", "/agents/\(agent)/proposals/\(proposal)", body)
  }

  // The user's context on a ticket, added by the engine to every agent started on it.
  func note(_ topic: Int) async throws -> String {
    struct R: Decodable { var text: String }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/topics/\(topic)/note")).text
  }
  func setNote(_ topic: Int, _ text: String) async throws { _ = try await call("PUT", "/topics/\(topic)/note", ["text": text]) }

  // The ticket's screenshots across its agents, newest first, captioned (engine/shots.mjs).
  func shots(_ topic: Int) async throws -> [Shot] { try Shot.decode(await call("GET", "/topics/\(topic)/shots")) }
  func branch(_ topic: Int) async throws -> BranchState? {
    struct R: Decodable { var branch: BranchState? }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/topics/\(topic)/branch")).branch
  }

  // A reminder on a ticket: kind date (dueAt) or prod; nil clears it.
  func setReminder(_ topic: Int, kind: String, dueAt: Date?, text: String) async throws {
    var body: [String: Any] = ["kind": kind, "text": text]
    if let dueAt { body["due_at"] = ISO8601DateFormatter().string(from: dueAt) }
    _ = try await call("PUT", "/topics/\(topic)/reminder", body)
  }
  func clearReminder(_ topic: Int) async throws { _ = try await call("DELETE", "/topics/\(topic)/reminder") }

  // Crew's notifications (Notifier): each one logged by the engine and pushed to the phone; alive every minute.
  func notify(topicIds: [Int], title: String, body: String, mac: String, push: Bool, agentId: Int? = nil, seq: Int? = nil, eventAt: String? = nil) async throws {
    var b: [String: Any] = ["topic_ids": topicIds, "title": title, "body": body, "mac": mac, "push": push]
    if let agentId { b["agent_id"] = agentId }
    if let seq { b["seq"] = seq }
    if let eventAt { b["event_at"] = eventAt }
    _ = try await call("POST", "/notifications", b)
  }
  // The notifications that named a ticket, or that an agent set off, oldest first.
  func notices(topic: Int) async throws -> [Notice] {
    struct R: Decodable { var notifications: [Notice] }
    return try EngineEvent.decoder.decode(R.self, from: await call("GET", "/topics/\(topic)/notifications")).notifications
  }
  func notices(agent: Int) async throws -> [Notice] {
    struct R: Decodable { var notifications: [Notice] }
    return try EngineEvent.decoder.decode(R.self, from: await call("GET", "/agents/\(agent)/notifications")).notifications
  }
  func notifierAlive() async throws { _ = try await call("POST", "/notifier-alive") }

  // The settings the engine keeps (the production check's): key → value.
  func settings() async throws -> [String: String] {
    struct R: Decodable { var settings: [String: String] }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/settings")).settings
  }
  func saveSettings(_ values: [String: String]) async throws -> [String: String] {
    struct R: Decodable { var settings: [String: String] }
    return try JSONDecoder().decode(R.self, from: await call("PUT", "/settings", values)).settings
  }

  // Each use's model and effort (engine/models.mjs).
  func models() async throws -> [AgentModels.Use] { try AgentModels.decode(await call("GET", "/models")) }
  // A value set by the user; the default one puts the default back.
  func setModel(_ use: String, _ field: AgentModels.Field, _ value: String) async throws {
    _ = try await call("PUT", "/models/\(use)", [field.rawValue: value])
  }

  // Each Notion database's statuses and the ones Crew moves a ticket to (engine/notion-status.mjs).
  // Crew on the phone (engine/phone.mjs): its state, on or off, a pairing code, a phone removed.
  func phone() async throws -> PhoneState { try JSONDecoder().decode(PhoneState.self, from: await call("GET", "/phone")) }
  func setPhone(_ on: Bool) async throws -> PhoneState { try JSONDecoder().decode(PhoneState.self, from: await call("PUT", "/phone", ["on": on])) }
  func phoneCode() async throws -> PhoneCode { try JSONDecoder().decode(PhoneCode.self, from: await call("POST", "/phone-code")) }
  func removePhone(_ id: Int) async throws { _ = try await call("DELETE", "/phones/\(id)") }

  func notionStatuses() async throws -> [NotionStatuses.Database] { try NotionStatuses.decode(await call("GET", "/statuses")) }
  // A role set by the user: a status, "" for none.
  func setNotionRole(_ database: String, _ role: NotionStatuses.Role, _ value: String) async throws {
    _ = try await call("PUT", "/statuses/\(database)", [role.rawValue: value])
  }
  // A notion_status card applied: the ticket's status written to Notion by the engine (refused when Notion is past it).
  func setNotionStatus(_ topic: Int, status: String, role: String?, agent: Int) async throws {
    var body: [String: Any] = ["status": status, "agent_id": agent]
    if let role { body["role"] = role }
    _ = try await call("POST", "/topics/\(topic)/status", body)
  }

  func startPilot(topics: [Int], text: String, name: String, query: String) async throws -> Int {
    struct R: Decodable { var id: Int }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/pilots", ["topic_ids": topics, "text": text, "name": name, "query": query])).id
  }

  func bases() async throws -> [NotionBase] {
    struct R: Decodable { var bases: [NotionBase] }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/bases")).bases
  }

  func createTicket(base: String, title: String) async throws -> CreatedTicket {
    try EngineEvent.decoder.decode(CreatedTicket.self, from: await call("POST", "/tickets", ["base": base, "title": title]))
  }


  func pilot(_ id: Int) async throws -> PilotQueue {
    try EngineEvent.decoder.decode(PilotQueue.self, from: await call("GET", "/pilots/\(id)"))
  }

  func setPilot(_ id: Int, parallel: Int? = nil, paused: Bool? = nil) async throws {
    var body: [String: Any] = [:]
    if let parallel { body["parallel"] = parallel }
    if let paused { body["paused"] = paused }
    _ = try await call("POST", "/pilots/\(id)", body)
  }

  // brief: the day's brief, for a conversation with Crew (the engine adds it once a day per conversation).
  func send(_ agent: Int, _ text: String, brief: String? = nil) async throws {
    var body: [String: Any] = ["text": text]
    if let brief, !brief.isEmpty { body["brief"] = brief }
    _ = try await call("POST", "/agents/\(agent)/messages", body)
  }

  // The user's conversations with Crew: a new one (or the empty one), named, archived, reopened.
  func newAssistant(brief: String) async throws -> Int {
    struct R: Decodable { var id: Int }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/assistants", ["brief": brief])).id
  }
  func renameAssistant(_ id: Int, _ title: String) async throws { _ = try await call("PUT", "/assistants/\(id)", ["title": title]) }
  func archiveAssistant(_ id: Int) async throws { _ = try await call("POST", "/assistants/\(id)/archive", [:]) }
  func reopenAssistant(_ id: Int) async throws { _ = try await call("POST", "/assistants/\(id)/reopen", [:]) }

  func answer(_ agent: Int, _ request: String, allow: Bool, message: String? = nil, input: [String: Any]? = nil, remember: Bool = false) async throws {
    var body: [String: Any] = ["allow": allow]
    if remember { body["remember"] = true }
    if let message { body["message"] = message }
    if let input { body["input"] = input }
    _ = try await call("POST", "/agents/\(agent)/answers/\(request)", body)
  }

  // What the IDE remembers of the user's answers (engine/memory.mjs), and forgetting one.
  struct Memory: Decodable, Identifiable {
    var id: Int
    var kind: String
    var scope: String
    var text: String
    var uses: Int
    var created_at: String
    var used_at: String?
  }
  func memories() async throws -> [Memory] {
    struct R: Decodable { var memories: [Memory] }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/memories")).memories
  }
  func instruct(_ text: String, scope: String) async throws { _ = try await call("POST", "/memories", ["text": text, "scope": scope]) }
  func forget(_ memory: Int) async throws { _ = try await call("DELETE", "/memories/\(memory)") }

  // The test browser's sites (engine/sites.mjs): the user's saved sessions and the autonomy they gave, by host.
  struct Site: Decodable, Identifiable, Equatable {
    var host: String
    var session_at: String?
    var autonomous: Bool
    var autonomous_at: String?
    var id: String { host }
  }
  func sites() async throws -> [Site] {
    struct R: Decodable { var sites: [Site] }
    return try JSONDecoder().decode(R.self, from: await call("GET", "/sites")).sites
  }
  func forgetSession(_ host: String) async throws { _ = try await call("DELETE", "/sites/\(host)/session") }
  func revokeAutonomy(_ host: String) async throws { _ = try await call("DELETE", "/sites/\(host)/autonomy") }

  func adopt(_ agent: Int) async throws -> Int {
    struct R: Decodable { var id: Int }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/agents/\(agent)/adopt")).id
  }

  // « Repartir à neuf » on a long ticket session: the new agent's id (the old one ends, its session kept).
  func fresh(_ agent: Int) async throws -> Int {
    struct R: Decodable { var id: Int }
    return try JSONDecoder().decode(R.self, from: await call("POST", "/agents/\(agent)/fresh")).id
  }

  // The demo engine's scripted world changing (a PR's CI going red…): ENGINE_DEMO only.
  func demo(_ trigger: String) async throws {
    _ = try await call("POST", "/demo/\(trigger)")
  }

  func usage() async throws -> Usage {
    try EngineEvent.decoder.decode(Usage.self, from: await call("GET", "/usage"))
  }

  func stop(_ agent: Int) async throws { _ = try await call("POST", "/agents/\(agent)/stop") }

  // The live events, until the connection drops (the caller reconnects).
  func stream() -> AsyncThrowingStream<EngineEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let (bytes, _) = try await URLSession.shared.bytes(for: request("GET", "/events"))
          for try await line in bytes.lines where line.hasPrefix("data: ") {
            if let e = try? EngineEvent.decoder.decode(EngineEvent.self, from: Data(line.dropFirst(6).utf8)) {
              continuation.yield(e)
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
