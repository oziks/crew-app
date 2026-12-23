import Foundation

// A notification Crew (or the poller, a reminder) sent the user, as the engine's journal keeps it (engine/notifications.mjs),
// and where it goes in a ticket's history: under the step that set it off. Pure, so `checks` tests it.
public struct Notice: Decodable, Identifiable, Equatable, Sendable {
  public var id: Int
  public var at: String
  public var source: String // crew | poller | reminder
  public var topicIds: [Int]
  public var title: String
  public var body: String
  public var mac: String // shown | osascript | crew (said by Crew already) | not allowed | failed: …
  public var phone: Int
  public var agentId: Int?
  public var seq: Int?
  public var eventAt: String?

  public init(id: Int, at: String, source: String = "crew", topicIds: [Int] = [], title: String = "", body: String = "", mac: String = "shown",
              phone: Int = 0, agentId: Int? = nil, seq: Int? = nil, eventAt: String? = nil) {
    (self.id, self.at, self.source, self.topicIds, self.title, self.body, self.mac, self.phone, self.agentId, self.seq, self.eventAt) =
      (id, at, source, topicIds, title, body, mac, phone, agentId, seq, eventAt)
  }

  public var date: Date? { Clock.parse(at) }
  // What it said, seen from a ticket's page: its own "#id title" heading left out, the rest kept (a grouped one whole).
  public func said(on topic: Int) -> String {
    let own = title.hasPrefix("#\(topic) ") && !body.isEmpty
    return own ? body : title + (body.isEmpty ? "" : "\n" + body)
  }
  // The moment it is about: the event's, else when it went.
  public var about: Date? { eventAt.flatMap(Clock.parse) ?? date }
  // The poller's or a reminder's line while Crew was running: Crew said it, so it is the same notification, not one more.
  public var echo: Bool { mac == "crew" }

  // Where it went, in a few words: "Mac 14:07", "Mac et téléphone 14:07", "Pas affichée 14:07", "Échec 14:07".
  public var mark: String {
    let time = date.map { Clock.hourMinute($0) } ?? ""
    let place: String
    switch mac {
    case "shown", "osascript": place = phone > 0 ? tr("Mac et téléphone") : "Mac"
    case "not allowed": place = phone > 0 ? tr("Téléphone") : tr("Pas affichée")
    default: place = mac.hasPrefix("failed") ? tr("Échec") : mac
    }
    return "\(place) \(time)"
  }

  // The ticket's history with its notifications: each one under the Notion step it is about (that step's time, a few
  // minutes after at most for an old one without its event's time); one set off by an agent, or matching no step, is a
  // step of its own. Echoes are left out.
  public static func place(_ notices: [Notice], in history: [Activity]) -> (under: [String: [Notice]], own: [Notice]) {
    var under: [String: [Notice]] = [:], own: [Notice] = []
    for n in notices where !n.echo {
      guard n.agentId == nil, let t = n.about else { own.append(n); continue }
      let exact = n.eventAt != nil
      let step = history.filter { a in
        guard a.agent == nil, let d = a.date else { return false }
        return exact ? abs(d.timeIntervalSince(t)) < 2 : (d <= t.addingTimeInterval(5) && d > t.addingTimeInterval(-300))
      }.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
      if let step { under[step.id, default: []].append(n) } else { own.append(n) }
    }
    return (under, own)
  }
}
