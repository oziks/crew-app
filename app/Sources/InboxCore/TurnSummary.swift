import Foundation

// The three lines an agent ends a working turn with (engine SUMMARY_RULE): "**Fait** : …", "**En cours** : …",
// "**Suite** : …". Recognized only as the text's last three non-empty lines, in that order; bold, list markers and
// accents optional. The text before them is the body, drawn as it came.
public struct TurnSummary: Equatable, Sendable {
  public var body: String
  public var done: String
  public var running: String
  public var next: String

  public init(body: String, done: String, running: String, next: String) {
    self.body = body; self.done = done; self.running = running; self.next = next
  }

  public static func parse(_ text: String) -> TurnSummary? {
    var lines = text.components(separatedBy: "\n")
    while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
    guard lines.count >= 3 else { return nil }
    let tail = lines.suffix(3).map { $0.trimmingCharacters(in: .whitespaces) }
    let labels = [["fait"], ["en cours"], ["suite"]]
    var values: [String] = []
    for (line, names) in zip(tail, labels) {
      guard let v = value(line, names) else { return nil }
      values.append(v)
    }
    let body = lines.dropLast(3).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return TurnSummary(body: body, done: values[0], running: values[1], next: values[2])
  }

  // "**Fait** : x", "**Fait :** x", "- Fait: x", "> **En cours** - x"… → "x"; nil when the line is not that label's.
  static func value(_ line: String, _ names: [String]) -> String? {
    var s = Substring(line)
    while let c = s.first, "-*>•_ ".contains(c) { s = s.dropFirst() }
    let folded = String(s).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    guard let name = names.first(where: { folded.hasPrefix($0) }) else { return nil }
    var rest = s.dropFirst(name.count)
    while let c = rest.first, "*_ \u{00A0}".contains(c) { rest = rest.dropFirst() }
    guard let sep = rest.first, ":\u{2014}\u{2013}-".contains(sep) else { return nil }
    rest = rest.dropFirst()
    let v = String(rest).replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
    let clean = v.hasPrefix("*") || v.hasPrefix("_") ? String(v.drop { $0 == "*" || $0 == "_" }).trimmingCharacters(in: .whitespaces) : v
    return clean.isEmpty ? nil : clean
  }
}
