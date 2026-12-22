import Foundation

// "demain 10h lancer le backfill", "en prod : lancer le backfill", "lundi relancer Sacha", "dans 2h vérifier les
// logs": the user writes a reminder in one line, the when anywhere in it; what is left is what to do then. No hour means
// 10:00, the production's hour. Pure, so `checks` tests it.
public struct ReminderText: Equatable, Sendable {
  public var kind: String // date | prod
  public var due: Date?
  public var text: String

  public init(kind: String, due: Date?, text: String) { self.kind = kind; self.due = due; self.text = text }

  public static func parse(_ line: String, now: Date = Date(), calendar: Calendar = .current) -> ReminderText? {
    var s = " " + line.lowercased().replacingOccurrences(of: "’", with: "'") + " "
    var original = " " + line.replacingOccurrences(of: "’", with: "'") + " "
    // Takes the first match of a pattern out of the line (both cases kept aligned), its groups returned.
    func take(_ pattern: String) -> [String]? {
      guard let re = try? NSRegularExpression(pattern: pattern),
            let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) else { return nil }
      let groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
      let lower = s.distance(from: s.startIndex, to: r.lowerBound), len = s.distance(from: r.lowerBound, to: r.upperBound)
      s.replaceSubrange(r, with: " ")
      let o = original.index(original.startIndex, offsetBy: lower)
      original.replaceSubrange(o..<original.index(o, offsetBy: len), with: " ")
      return groups
    }
    let cal = calendar
    var kind = "date"
    var due: Date?
    // "J'attends Robin, relance jeudi": waiting on someone. The rest names who; no date, the next working day at 10.
    let waits = take(#"\s(?:j'attends|attends|en attente de|attente de|attente)(?=\s)"#) != nil
    if waits {
      kind = "wait"
      _ = take(#"\s(?:relance(?:r)?|relancer le|relance le)(?=[\s:,.;!-])"#)
    }

    if !waits, take(#"\s(?:(?:quand|une fois|dès que|des que|lorsque) (?:c'est |ce sera |ce sera passé |c'est passé )?)?(?:après la |apres la |dès la |des la |en |la )?(?:prod|production)(?:\s(?:est )?(?:passée|passee|faite))?(?=[\s:,.;!-])"#) != nil {
      kind = "prod"
    } else if let g = take(#"\sdans\s(\d+)\s?(minutes?|min|heures?|h|jours?|j)(?=[\s:,.;!-])"#), let n = Int(g[1]) {
      let unit: Calendar.Component = g[2].hasPrefix("m") ? .minute : g[2].hasPrefix("h") ? .hour : .day
      due = cal.date(byAdding: unit, value: n, to: now)
    } else {
      let time = take(#"\s(?:à |a |vers )?(\d{1,2})\s?(?:h|:)\s?(\d{2})?(?=[\s:,.;!-])"#)
      let hour = time.flatMap { Int($0[1]) }, minute = time.flatMap { Int($0[2]) } ?? 0
      var day: Date?
      let names = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]
      if let g = take(#"\s(aujourd'hui|ce matin|cet après-midi|cet aprem|cet aprèm|ce soir|après-demain|apres-demain|demain|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(?=[\s:,.;!-])"#) {
        switch g[1] {
        case "aujourd'hui", "ce matin", "cet après-midi", "cet aprem", "cet aprèm", "ce soir": day = now
        case "demain": day = cal.date(byAdding: .day, value: 1, to: now)
        case "après-demain", "apres-demain": day = cal.date(byAdding: .day, value: 2, to: now)
        default:
          let want = names.firstIndex(of: g[1])! + 1
          day = (1...7).lazy.compactMap { cal.date(byAdding: .day, value: $0, to: now) }.first { cal.component(.weekday, from: $0) == want }
        }
        let fallback = ["ce soir": 18, "cet après-midi": 14, "cet aprem": 14, "cet aprèm": 14, "ce matin": 9][g[1]] ?? 10
        if let d = day { due = cal.date(bySettingHour: hour ?? fallback, minute: minute, second: 0, of: d) }
      } else if let g = take(#"\s(?:le )?(\d{1,2})/(\d{1,2})(?=[\s:,.;!-])"#), let dd = Int(g[1]), let mm = Int(g[2]) {
        var c = cal.dateComponents([.year], from: now)
        c.month = mm; c.day = dd; c.hour = hour ?? 10; c.minute = minute
        if var d = cal.date(from: c) {
          if d < now { d = cal.date(byAdding: .year, value: 1, to: d) ?? d }
          due = d
        }
      } else if let hour {
        // An hour alone: today if still to come, else tomorrow.
        if let d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) {
          due = d > now ? d : cal.date(byAdding: .day, value: 1, to: d)
        }
      }
      if due == nil, waits { // the next working day, at 10
        due = (1...7).lazy.compactMap { cal.date(byAdding: .day, value: $0, to: now) }
          .first { !cal.isDateInWeekend($0) }
          .flatMap { cal.date(bySettingHour: 10, minute: 0, second: 0, of: $0) }
      }
      if due == nil { return nil }
    }
    // What is left, without the words that only ask for a reminder.
    var text = original.trimmingCharacters(in: .whitespaces)
    for lead in ["rappelle-moi de ", "rappelle moi de ", "rappelle-moi ", "me rappeler de ", "rappel : ", "rappel: ", "rappel ", "pour ", "de "] where text.lowercased().hasPrefix(lead) {
      text = String(text.dropFirst(lead.count))
    }
    text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: " :,;-–."))
    if let f = text.first { text = f.uppercased() + text.dropFirst() }
    return ReminderText(kind: kind, due: due, text: text)
  }

  // What the user reads before ↵: "Demain 10:00 · Lancer le backfill".
  public func preview(now: Date = Date()) -> String {
    let when = kind == "prod" ? "Quand c’est en prod" : Reminder(kind: "date", dueAt: due.map { ISO8601DateFormatter().string(from: $0) }).when(now: now)
    if kind == "wait" { return "J’attends" + (text.isEmpty ? "" : " " + text) + " · relance " + when }
    let w = when.prefix(1).uppercased() + when.dropFirst()
    return text.isEmpty ? w : "\(w) · \(text)"
  }
}
