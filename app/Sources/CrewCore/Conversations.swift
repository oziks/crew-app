import Foundation

// The user's conversations with Crew, as the assistant page lists them: their names, when they last moved, the band
// above one that crossed a day or grew long. Pure, so `checks` tests it.
public enum Conversations {
  // A conversation's name: its title (Crew's or the user's), else their first message, else « Nouvelle conversation ». The
  // engine cuts a first message at 40 characters: the name then ends on a whole word.
  public static func title(_ label: String?) -> String {
    guard var l = label?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty else { return tr("Nouvelle conversation") }
    if l.count >= 40, let sp = l.lastIndex(of: " ") {
      l = String(l[..<sp]).trimmingCharacters(in: CharacterSet(charactersIn: " :,;")) + "…"
    }
    return l
  }

  // Its last activity, as a list says it: 08:52, Hier, Mardi, 12 déc.
  public static func when(_ d: Date?, now: Date = Date(), calendar cal: Calendar = .current) -> String {
    guard let d else { return "" }
    let locale = L10n.locale
    if cal.isDate(d, inSameDayAs: now) {
      return d.formatted(Date.FormatStyle(timeZone: cal.timeZone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale))
    }
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
    if days == 1 { return tr("Hier") }
    if days < 7 {
      let w = d.formatted(Date.FormatStyle(timeZone: cal.timeZone).weekday(.wide).locale(locale))
      return w.prefix(1).uppercased() + w.dropFirst()
    }
    return d.formatted(Date.FormatStyle(timeZone: cal.timeZone).day().month(.abbreviated).locale(locale))
  }

  public static let groups = ["Aujourd’hui", "Hier", "Cette semaine", "Plus tôt"]

  // The list's group for that last activity.
  public static func group(_ d: Date?, now: Date = Date(), calendar cal: Calendar = .current) -> String {
    guard let d else { return "Plus tôt" }
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
    return days <= 0 ? groups[0] : days == 1 ? groups[1] : days < 7 ? groups[2] : groups[3]
  }

  // Past this, the band says the conversation is long: a fresh one reads better and costs less. Never automatic.
  public static let longContext = 100_000

  public enum Band: Equatable, Sendable {
    case archived // archived: reopen it, or write to it
    case newDay // last moved before today: the brief goes with the next message, the context stays
    case long(Int) // its context, in thousands of tokens
  }

  // What the band above a conversation says, if anything: one line at a time, archived first, then a long one, then
  // a new day. A conversation never written to has none.
  public static func band(archived: Bool, last: Date?, written: Bool, tokens: Int?, now: Date = Date(), calendar cal: Calendar = .current) -> Band? {
    if archived { return .archived }
    guard written else { return nil }
    if let tokens, tokens >= longContext { return .long(tokens / 1000) }
    if let last, !cal.isDate(last, inSameDayAs: now) { return .newDay }
    return nil
  }

  // A ticket agent's session: past this, its band offers a fresh agent seeded with a recap. Higher than a conversation's:
  // a fix agent starts with the ticket, the repo's rules and its tools (100 k reached on its first turns).
  public static let agentLongContext = 150_000

  public enum AgentBand: Equatable, Sendable {
    case long(Int) // its context, in thousands of tokens: « Repartir à neuf »
    case ciWatched(Int) // it waits while its PR's checks run, Crew wakes it: the PR's number
  }

  // The band above a ticket agent's transcript, one line at a time: a long session first (the only one with a gesture),
  // then a CI Crew watches for it. None for an ended agent, nor for a pilot, a drafter or the assistant.
  public static func agentBand(kind: String, status: String, tokens: Int?, prs: [PR]) -> AgentBand? {
    guard ["fix", "chat", "analyse"].contains(kind), !["ended", "preparing"].contains(status) else { return nil }
    if let tokens, tokens >= agentLongContext { return .long(tokens / 1000) }
    if kind != "analyse", status == "input",
       let pr = prs.first(where: { ($0.state == "open" || $0.state == nil) && $0.checks == "pending" }) { return .ciWatched(pr.number) }
    return nil
  }
}
