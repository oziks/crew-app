import Foundation

// A message's markdown, cut into blocks: paragraphs (inline markdown), headings, lists, quotes, tables, fenced code, rules.
public struct ListItem: Equatable {
  public var depth: Int // 0 at the margin, 1 per two spaces (or a tab) of indent
  public var marker: String? // "3." for a numbered item, nil for a bullet
  public var text: String
  public init(depth: Int, marker: String?, text: String) { self.depth = depth; self.marker = marker; self.text = text }
}

public enum MarkdownBlock: Equatable {
  case text(String)
  case heading(level: Int, text: String)
  case list([ListItem])
  case quote(String)
  case table(header: [String], rows: [[String]])
  case code(language: String?, code: String)
  case rule
}

public enum Markdown {
  public static func blocks(_ s: String) -> [MarkdownBlock] {
    var out: [MarkdownBlock] = []
    var para: [String] = []
    var items: [ListItem] = []
    var quote: [String] = []
    var table: [[String]] = []
    var fence: (marker: String, language: String?, lines: [String])?
    func flush() {
      let text = para.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty { out.append(.text(text)) }
      para = []
      if !items.isEmpty { out.append(.list(items)); items = [] }
      if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
      if !table.isEmpty {
        let rows = table.filter { !isDivider($0) }
        if let header = rows.first { out.append(.table(header: header, rows: Array(rows.dropFirst()))) }
        table = []
      }
    }
    for line in s.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if var f = fence {
        if trimmed.hasPrefix(f.marker) && trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "`~")).isEmpty {
          out.append(.code(language: f.language, code: f.lines.joined(separator: "\n")))
          fence = nil
        } else {
          f.lines.append(line)
          fence = f
        }
        continue
      }
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        flush()
        let marker = String(trimmed.prefix(while: { $0 == "`" || $0 == "~" }))
        let language = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        fence = (marker, language.isEmpty ? nil : language.lowercased(), [])
      } else if trimmed.isEmpty {
        flush()
      } else if let level = heading(trimmed) {
        flush()
        out.append(.heading(level: level, text: String(trimmed.dropFirst(level + 1))))
      } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
        flush()
        out.append(.rule)
      } else if let item = listItem(line) {
        if items.isEmpty { flush() }
        items.append(item)
      } else if trimmed.hasPrefix(">") {
        if quote.isEmpty { flush() }
        quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
      } else if trimmed.hasPrefix("|") && trimmed.count > 1 {
        if table.isEmpty { flush() }
        table.append(cells(trimmed))
      } else if !items.isEmpty && line.first == " " {
        items[items.count - 1].text += " " + trimmed // a wrapped item
      } else {
        if !items.isEmpty || !quote.isEmpty || !table.isEmpty { flush() }
        para.append(line)
      }
    }
    if let f = fence { out.append(.code(language: f.language, code: f.lines.joined(separator: "\n"))) } // unclosed: still code
    flush()
    return out
  }

  private static func heading(_ line: String) -> Int? {
    let hashes = line.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
    return hashes
  }

  private static func listItem(_ line: String) -> ListItem? {
    let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
    let rest = line.drop { $0 == " " || $0 == "\t" }
    if let first = rest.first, "-*+•".contains(first), rest.dropFirst().first == " " {
      return ListItem(depth: indent / 2, marker: nil, text: String(rest.dropFirst(2)))
    }
    let digits = rest.prefix { $0.isNumber }
    if !digits.isEmpty, digits.count < 4, let sep = rest.dropFirst(digits.count).first, sep == "." || sep == ")",
       rest.dropFirst(digits.count + 1).first == " " {
      return ListItem(depth: indent / 2, marker: digits + ".", text: String(rest.dropFirst(digits.count + 2)))
    }
    return nil
  }

  private static func cells(_ row: String) -> [String] {
    var r = row.trimmingCharacters(in: .whitespaces)
    if r.hasPrefix("|") { r.removeFirst() }
    if r.hasSuffix("|") { r.removeLast() }
    return r.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
  }

  private static func isDivider(_ cells: [String]) -> Bool {
    cells.allSatisfy { c in !c.isEmpty && c.allSatisfy { ":- ".contains($0) } }
  }
}

// Syntax highlighting without a dependency: a few regular expressions per language, enough to read code at a glance.
public enum TokenKind: Equatable { case keyword, string, number, comment, type, added, removed, meta }

public struct Token: Equatable {
  public var location: Int // UTF-16 offsets
  public var length: Int
  public var kind: TokenKind
}

public enum Highlight {
  static let aliases: [String: String] = [
    "ts": "c", "tsx": "c", "typescript": "c", "js": "c", "jsx": "c", "mjs": "c", "javascript": "c", "swift": "c",
    "go": "c", "java": "c", "kotlin": "c", "rust": "c", "c": "c", "cpp": "c", "css": "c", "scss": "c",
    "py": "python", "python": "python",
    "sh": "bash", "bash": "bash", "zsh": "bash", "shell": "bash", "console": "bash", "shellsession": "bash",
    "json": "json", "jsonc": "json", "diff": "diff", "patch": "diff", "sql": "sql", "yaml": "yaml", "yml": "yaml",
  ]

  // The language of a fence's hint, or a guess from the code itself.
  public static func language(_ hint: String?, _ code: String) -> String? {
    if let hint, let l = aliases[hint.lowercased()] { return l }
    let head = code.trimmingCharacters(in: .whitespacesAndNewlines)
    if head.hasPrefix("diff --git") || head.hasPrefix("--- ") || head.hasPrefix("@@ ") { return "diff" }
    if (head.hasPrefix("{") || head.hasPrefix("[")),
       (try? JSONSerialization.jsonObject(with: Data(head.utf8), options: [.fragmentsAllowed])) != nil { return "json" }
    return hint == nil ? nil : "c"
  }

  public static func tokens(_ code: String, language: String?) -> [Token] {
    guard let language, let rules = rules[language] else { return [] }
    let ns = code as NSString
    // A lexer's scan: from where the last token ended, the token that starts first wins (a string swallows the `//`
    // inside it, a comment the words inside it); at the same place, the earlier rule. Each rule's next match is kept
    // and only searched again once the scan has passed it.
    let length = ns.length
    var next: [NSRange?] = Array(repeating: nil, count: rules.count)
    func find(_ k: Int, from pos: Int) -> NSRange? {
      let (regex, _, group) = rules[k]
      var start = pos
      while start < length, let m = regex.firstMatch(in: code, range: NSRange(location: start, length: length - start)) {
        let r = m.range(at: group)
        if r.location != NSNotFound, r.length > 0 { return r }
        start = max(m.range.location + max(m.range.length, 1), start + 1)
      }
      return nil
    }
    for k in rules.indices { next[k] = find(k, from: 0) }
    var out: [Token] = []
    var pos = 0
    while true {
      var best: (k: Int, r: NSRange)?
      for k in rules.indices {
        if let r = next[k], r.location < pos { next[k] = find(k, from: pos) }
        guard let r = next[k] else { continue }
        if best == nil || r.location < best!.r.location { best = (k, r) }
      }
      guard let best else { break }
      out.append(Token(location: best.r.location, length: best.r.length, kind: rules[best.k].1))
      pos = best.r.location + best.r.length
    }
    return out
  }

  private static func re(_ p: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    try! NSRegularExpression(pattern: p, options: options.union(.anchorsMatchLines))
  }
  private static func words(_ list: String, caseInsensitive: Bool = false) -> NSRegularExpression {
    re("\\b(?:" + list.split(separator: " ").joined(separator: "|") + ")\\b", caseInsensitive ? .caseInsensitive : [])
  }

  static let strings = [
    (re(#""(?:\\.|[^"\\\n])*""#), TokenKind.string, 0),
    (re(#"'(?:\\.|[^'\\\n])*'"#), TokenKind.string, 0),
  ]
  static let number = (re(#"\b\d+(?:\.\d+)?\b"#), TokenKind.number, 0)

  static let rules: [String: [(NSRegularExpression, TokenKind, Int)]] = [
    "c": [
      (re(#"//.*$"#), .comment, 0), (re(#"/\*[\s\S]*?\*/"#), .comment, 0),
    ] + strings + [
      (re(#"`(?:\\.|[^`\\])*`"#), .string, 0),
      (words("import export from as default const let var function return if else for while do switch case break continue new class extends implements interface type enum async await try catch finally throw typeof instanceof in of this super null undefined true false void static public private protected readonly func struct protocol extension guard defer self nil init some any where package fn impl pub mut match use go chan select range"), .keyword, 0),
      number,
      (re(#"\b[A-Z][A-Za-z0-9_]*\b"#), .type, 0),
    ],
    "python": [(re(#"#.*$"#), .comment, 0), (re(#"(?:'''|\"\"\")[\s\S]*?(?:'''|\"\"\")"#), .string, 0)] + strings + [
      (words("def class return if elif else for while in not and or is import from as with try except finally raise lambda yield None True False pass break continue async await self global nonlocal"), .keyword, 0),
      number,
      (re(#"\b[A-Z][A-Za-z0-9_]*\b"#), .type, 0),
    ],
    "bash": [(re(#"(?:^|\s)(#.*)$"#), .comment, 1)] + strings + [
      (re(#"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9@#?*]"#), .type, 0),
      (words("if then else elif fi for while until do done case esac function return export local in select"), .keyword, 0),
      (re(#"(?:^|[|;&(]\s*|\$\(\s*)([A-Za-z_][\w.-]*)"#), .keyword, 1), // the command of each pipeline stage
      (re(#"(?<=\s)--?[A-Za-z][\w-]*"#), .meta, 0),
      number,
    ],
    "json": [
      (re(#""(?:\\.|[^"\\\n])*"(?=\s*:)"#), .type, 0),
      (re(#""(?:\\.|[^"\\\n])*""#), .string, 0),
      (words("true false null"), .keyword, 0),
      (re(#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#), .number, 0),
    ],
    "diff": [
      (re(#"^(?:diff --git|index |\+\+\+ |--- ).*$"#), .meta, 0),
      (re(#"^@@.*$"#), .meta, 0),
      (re(#"^\+.*$"#), .added, 0),
      (re(#"^-.*$"#), .removed, 0),
    ],
    "sql": [(re(#"--.*$"#), .comment, 0)] + strings + [
      (words("select from where and or not insert into values update set delete create table index alter drop join left right inner outer on group by order having limit offset as distinct null is in exists case when then else end returning with union all primary key references default", caseInsensitive: true), .keyword, 0),
      number,
    ],
    "yaml": [(re(#"(?:^|\s)(#.*)$"#), .comment, 1), (re(#"^\s*-?\s*([\w.-]+)(?=:)"#), .type, 1)] + strings + [
      (words("true false null yes no"), .keyword, 0),
      number,
    ],
  ]
}
