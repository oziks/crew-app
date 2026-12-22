import Foundation

// "#49" in an agent's words becomes a link when the inbox knows it: a ticket opens its tab (inbox-ide://open/49), a PR
// its page on GitHub. Unknown numbers stay text (no guessing whether #19782 is a PR or a ticket), and code spans and
// links already there are left alone. Pure, so `checks` tests it.
public enum InboxLinks {
  public static func link(_ text: String, topics: Set<Int>, prs: [Int: String]) -> String {
    guard text.contains("#") else { return text }
    let re = try! NSRegularExpression(pattern: #"(?<![\w\[/#&])#(\d{1,6})\b(?!\])"#)
    // Odd parts are inside backticks: code, kept as written.
    return text.components(separatedBy: "`").enumerated().map { i, part in
      guard i % 2 == 0 else { return part }
      var out = part
      for m in re.matches(in: part, range: NSRange(part.startIndex..., in: part)).reversed() {
        guard let r = Range(m.range, in: out), let nr = Range(m.range(at: 1), in: out), let n = Int(out[nr]) else { continue }
        if topics.contains(n) { out.replaceSubrange(r, with: "[#\(n)](inbox-ide://open/\(n))") }
        else if let url = prs[n] { out.replaceSubrange(r, with: "[#\(n)](\(url))") }
      }
      return out
    }.joined(separator: "`")
  }

  // The panel's hand-off to Crew: inbox-ide://topic/<id>?do=<action>[&agent=<id>][&request=1]. request: opened for what
  // an agent asks, Crew lands on the agent asking (the oldest ask first); links without it work as before.
  public static func ide(topic: Int, _ action: String, agent: Int? = nil, request: Bool = false) -> String {
    "inbox-ide://topic/\(topic)?do=\(action)" + (agent.map { "&agent=\($0)" } ?? "") + (request ? "&request=1" : "")
  }

  // The ticket a link opens, nil for any other link.
  public static func topic(_ url: URL) -> Int? {
    url.scheme == "inbox-ide" && url.host == "open" ? Int(url.lastPathComponent) : nil
  }
}
