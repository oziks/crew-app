import AppKit
import InboxCore
import UserNotifications

// Crew tells the user when a ticket enters À moi (InboxCore Attention): a macOS notification of Crew's own (clicked, it
// opens the ticket), logged by the engine and pushed to their phone. It says it is alive every minute, so the poller and
// the reminders stay quiet meanwhile and nothing comes twice. Only in the real app: never in a selftest or a demo.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static var shared: Notifier?
  let model: IDEModel
  // Each key told, with when it was last in À moi: one that blinks out for a refresh and back is not news; one gone
  // for half an hour is.
  private var known: [String: Double]? = Store.defaults.dictionary(forKey: "attention.told") as? [String: Double] {
    didSet { Store.defaults.set(known, forKey: "attention.told") }
  }
  private static let forget: Double = 30 * 60
  private var allowed = false

  init(model: IDEModel) {
    self.model = model
    super.init()
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in Task { @MainActor in self.allowed = ok } }
    Task {
      while !Task.isCancelled {
        try? await self.model.engine.notifierAlive()
        try? await Task.sleep(for: .seconds(60))
      }
    }
    Task {
      try? await Task.sleep(for: .seconds(8)) // the feed and the agents read first
      while !Task.isCancelled {
        self.check()
        try? await Task.sleep(for: .seconds(15))
      }
    }
  }

  func check() {
    // Allowed or not is read again each pass: the user may allow Crew in Réglages Système while it runs.
    UNUserNotificationCenter.current().getNotificationSettings { s in
      let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
      Task { @MainActor in self.allowed = ok }
    }
    guard !model.topics.isEmpty, !model.agents.isEmpty else { return }
    let now = Attention.entries(model.topics, agents: model.ballAgents, seen: model.seen)
    let t = Date().timeIntervalSince1970
    let news = Attention.news(now, known: known.map { Set($0.filter { t - $0.value < Self.forget }.keys) })
    var told = (known ?? [:]).filter { t - $0.value < Self.forget }
    for e in now { told[e.key] = t }
    known = told
    guard let m = Attention.message(news) else { return }
    let ids = news.map(\.id)
    let onlyRequests = news.allSatisfy { $0.why == .request } // the engine pushes those to the phone as they come
    var mac = "shown"
    if allowed {
      let c = UNMutableNotificationContent()
      c.title = m.title; c.body = m.body; c.sound = .default
      c.userInfo = ["topic": ids.count == 1 ? ids[0] : 0]
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    } else {
      // Not allowed (yet) in Réglages Système › Notifications: still said, as the poller did, never lost.
      mac = "osascript"
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      p.arguments = ["-e", "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run", m.title, m.body]
      do { try p.run() } catch { mac = "failed: \(error.localizedDescription)" }
    }
    // One row per ticket it names, each with what set it off (its history's mark); pushed to the phone once.
    Task {
      for (i, e) in news.enumerated() {
        try? await model.engine.notify(topicIds: [e.id], title: m.title, body: m.body, mac: mac, push: i == 0 && !onlyRequests,
                                       agentId: e.agentId, seq: e.seq, eventAt: e.stamp.isEmpty ? nil : e.stamp)
        await model.loadNotices(e.id)
        if let a = e.agentId { await model.loadAgentNotices(a) }
      }
    }
  }

  // Shown even while Crew is in front: À moi may not be the page open.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                          withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.banner, .sound])
  }

  // Clicked: Crew in front, on the ticket (one) or on À moi (several).
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                          withCompletionHandler done: @escaping () -> Void) {
    let id = response.notification.request.content.userInfo["topic"] as? Int ?? 0
    Task { @MainActor in
      NSApp.activate(ignoringOtherApps: true)
      MenuBar.front()
      if id > 0 { self.model.openTicket(id, toRequest: true) } else { self.model.setScope(.waiting) }
      done()
    }
  }
}
