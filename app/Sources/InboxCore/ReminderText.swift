import Foundation

// "demain 10h lancer le backfill", "en prod : lancer le backfill", "lundi relancer Sacha", "dans 2h vérifier les
// logs": the user writes a reminder in one line, the when anywhere in it; what is left is what to do then. No hour means
// 10:00, the production's hour. French or English whatever the UI language ("tomorrow 10am run the backfill", "in prod:
// …", "waiting for Sam on the examples"); only a date's order follows it (22/12 in French, 12/22 in English, unless the
// numbers say otherwise). Pure, so `checks` tests it.
public struct ReminderText: Equatable, Sendable {
  public var kind: String // date | prod
  public var due: Date?
  public var text: String

  public init(kind: String, due: Date?, text: String) { self.kind = kind; self.due = due; self.text = text }

  public static func parse(_ line: String, now: Date = Date(), calendar: Calendar = .current, monthFirst: Bool = L10n.isEnglish) -> ReminderText? {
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
    // "J'attends Robin, relance jeudi", "waiting for Robin, follow up thursday": waiting on someone. The rest names who;
    // no date, the next working day at 10.
    let waits = take(#"\s(?:j'attends|attends|en attente de|attente de|attente|(?:i'm |i am |im )?waiting (?:for|on)|wait (?:for|on))(?=\s)"#) != nil
    if waits {
      kind = "wait"
      _ = take(#"\s(?:relance(?:r)?|relancer le|relance le|follow(?:-| )?up(?: with| on)?|chase(?: up)?|ping)(?=[\s:,.;!-])"#)
    }

    if !waits, take(#"\s(?:(?:quand|une fois|dès que|des que|lorsque) (?:c'est |ce sera |ce sera passé |c'est passé )?)?(?:après la |apres la |dès la |des la |en |la )?(?:prod|production)(?:\s(?:est )?(?:passée|passee|faite))?(?=[\s:,.;!-])"#
        + #"|\s(?:(?:when|once|as soon as|after) (?:it's |it is |it has been |it gets |it goes )?(?:(?:in|on|to|into) )?(?:the )?(?:prod|production|release|deploy|released|deployed|shipped|live)|in (?:prod|production)|on (?:the )?(?:release|deploy|prod))(?=[\s:,.;!-])"#) != nil {
      kind = "prod"
    } else if let g = take(#"\s(?:dans|in)\s(\d+|an?)\s?(minutes?|mins?|heures?|hours?|hrs?|h|jours?|days?|j|d|semaines?|weeks?|w)(?=[\s:,.;!-])"#),
              let n = Int(g[1]) ?? (g[1].hasPrefix("a") ? 1 : nil) {
      let u = g[2]
      let (unit, count): (Calendar.Component, Int) = u.hasPrefix("m") ? (.minute, n) : u.hasPrefix("h") ? (.hour, n)
        : u.hasPrefix("s") || u.hasPrefix("w") ? (.day, 7 * n) : (.day, n)
      due = cal.date(byAdding: unit, value: count, to: now)
    } else {
      // "10h", "14h30", "14:00", "10am", "10:30pm", "à 10", "at 10".
      var hour: Int?, minute = 0
      if let g = take(#"\s(?:(?:à|a|vers|at|around|by) )?(?:(\d{1,2})\s?(?:h|:)\s?(\d{2})?\s?(am|pm)?|(\d{1,2})\s?(am|pm))(?=[\s:,.;!-])"#) {
        hour = Int(g[1]) ?? Int(g[4]); minute = Int(g[2]) ?? 0
        let half = g[3].isEmpty ? g[5] : g[3]
        if let h = hour, half == "pm", h < 12 { hour = h + 12 }
        if hour == 12, half == "am" { hour = 0 }
      } else if let g = take(#"\s(?:à|vers|at|around) (\d{1,2})(?=[\s:,.;!-])"#) {
        hour = Int(g[1])
      }
      if let h = hour, h > 23 { hour = nil }
      var day: Date?
      let names = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]
      let english = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
      if let g = take(#"\s(aujourd'hui|ce matin|cet après-midi|cet aprem|cet aprèm|ce soir|après-demain|apres-demain|demain|(?:la )?semaine prochaine|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche"#
                      + #"|today|this morning|this afternoon|this evening|tonight|(?:the )?day after tomorrow|tomorrow|next week"#
                      + #"|(?:on |next |this )?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))(?=[\s:,.;!-])"#) {
        let word = g[1].replacingOccurrences(of: #"^(?:on |next |this |the |la )"#, with: "", options: .regularExpression)
        switch word {
        case "aujourd'hui", "ce matin", "cet après-midi", "cet aprem", "cet aprèm", "ce soir",
             "today", "this morning", "this afternoon", "this evening", "tonight": day = now
        case "demain", "tomorrow": day = cal.date(byAdding: .day, value: 1, to: now)
        case "après-demain", "apres-demain", "day after tomorrow": day = cal.date(byAdding: .day, value: 2, to: now)
        default:
          // A weekday is the next one; next week, its Monday.
          let monday = word.hasSuffix("week") || word.hasPrefix("semaine")
          let want = monday ? 2 : (names.firstIndex(of: word) ?? english.firstIndex(of: word) ?? 1) + 1
          day = (1...7).lazy.compactMap { cal.date(byAdding: .day, value: $0, to: now) }.first { cal.component(.weekday, from: $0) == want }
        }
        let fallback = ["ce soir": 18, "this evening": 18, "tonight": 18, "cet après-midi": 14, "cet aprem": 14, "cet aprèm": 14,
                        "this afternoon": 14, "ce matin": 9, "this morning": 9][word] ?? 10
        if let d = day { due = cal.date(bySettingHour: hour ?? fallback, minute: minute, second: 0, of: d) }
      } else if let g = take(#"\s(?:le |on )?(\d{1,2})/(\d{1,2})(?=[\s:,.;!-])"#), let a = Int(g[1]), let b = Int(g[2]) {
        let (dd, mm) = a > 12 ? (a, b) : b > 12 ? (b, a) : monthFirst ? (b, a) : (a, b)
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
    for lead in ["rappelle-moi de ", "rappelle moi de ", "rappelle-moi ", "me rappeler de ", "rappel : ", "rappel: ", "rappel ", "pour ", "de ",
                 "remind me to ", "remind me ", "reminder: ", "reminder ", "to "] where text.lowercased().hasPrefix(lead) {
      text = String(text.dropFirst(lead.count))
    }
    text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: " :,;-–."))
    if let f = text.first { text = f.uppercased() + text.dropFirst() }
    return ReminderText(kind: kind, due: due, text: text)
  }

  // The line that sets this reminder again, for the user to change it: the when as they would type it, which parse reads
  // back (« jeudi 10:00 », not the list's « jeu. 10:00 »).
  public static func line(_ r: Reminder, now: Date = Date(), calendar: Calendar = .current) -> String {
    let colon = L10n.isEnglish ? ": " : " : "
    guard r.kind != "prod", let due = r.due else { return tr("en prod") + (r.text.isEmpty ? "" : colon + r.text) }
    var cal = calendar
    cal.locale = L10n.locale
    let c = cal.dateComponents([.hour, .minute, .day, .month, .weekday], from: due)
    let time = String(format: "%02d:%02d", c.hour ?? 10, c.minute ?? 0)
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day ?? 0
    let date = L10n.isEnglish ? String(format: "%02d/%02d", c.month ?? 1, c.day ?? 1) : String(format: "%02d/%02d", c.day ?? 1, c.month ?? 1)
    let when = days == 0 ? tr("aujourd’hui %@", time) : days == 1 ? tr("demain %@", time)
      : days > 1 && days < 7 ? "\(cal.weekdaySymbols[(c.weekday ?? 1) - 1].lowercased()) \(time)"
      : tr("%@ à %@", date, time)
    if r.kind == "wait" { return tr("j’attends %@, relance %@", r.text, when) }
    return when + (r.text.isEmpty ? "" : colon + r.text)
  }

  // What the user reads before ↵: "Demain 10:00 · Lancer le backfill".
  public func preview(now: Date = Date()) -> String {
    let when = kind == "prod" ? tr("Quand c’est en prod") : Reminder(kind: "date", dueAt: due.map { ISO8601DateFormatter().string(from: $0) }).when(now: now)
    if kind == "wait" { return text.isEmpty ? tr("J’attends · relance %@", when) : tr("J’attends %@ · relance %@", text, when) }
    let w = when.prefix(1).uppercased() + when.dropFirst()
    return text.isEmpty ? w : "\(w) · \(text)"
  }
}
