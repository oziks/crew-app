import Foundation

// Terminal color codes (ANSI SGR: ESC[…m) in a command's output, split into runs of text with their style. Agents'
// tool output often keeps them (test runners, servers); the escape byte is sometimes lost, so "[36m" alone counts.
public enum Ansi {
  public enum Tone: Sendable { case faint, red, green, amber, blue, cyan, bright }
  public struct Run: Equatable, Sendable {
    public var text: String
    public var tone: Tone?
    public var bold: Bool
    public var dim: Bool
  }

  static let pattern = try! NSRegularExpression(pattern: "\u{1B}?\\[([0-9;]*)m")

  public static func has(_ s: String) -> Bool {
    pattern.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
  }

  public static func runs(_ s: String) -> [Run] {
    var out: [Run] = []
    var tone: Tone? = nil
    var bold = false, dim = false
    let ns = s as NSString
    var last = 0
    func add(_ text: String) { if !text.isEmpty { out.append(Run(text: text, tone: tone, bold: bold, dim: dim)) } }
    for m in pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
      add(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
      last = m.range.location + m.range.length
      let codes = ns.substring(with: m.range(at: 1)).split(separator: ";").compactMap { Int($0) }
      for c in codes.isEmpty ? [0] : codes {
        switch c {
        case 0: tone = nil; bold = false; dim = false
        case 1: bold = true
        case 2: dim = true
        case 22: bold = false; dim = false
        case 39: tone = nil
        case 30, 90: tone = .faint
        case 31, 91: tone = .red
        case 32, 92: tone = .green
        case 33, 93: tone = .amber
        case 34, 94, 35, 95: tone = .blue // magenta reads as the accent: no violet
        case 36, 96: tone = .cyan
        case 37, 97: tone = .bright
        default: break
        }
      }
    }
    add(ns.substring(from: last))
    return out
  }
}
