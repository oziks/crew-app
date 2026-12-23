import AppKit
import InboxCore
import SwiftUI

public extension Ink {
  static func token(_ kind: TokenKind) -> Color {
    switch kind {
    case .keyword: return blueLight
    case .string: return green
    case .number: return amber
    case .comment: return faint
    case .type: return cyan
    case .added: return green
    case .removed: return red
    case .meta: return muted
    }
  }
}

public enum Colorize {
  // The code with its tokens colored; the rest keeps the view's color.
  // Kept per code and language: a conversation redraws its blocks often, the scan and the colors are paid once.
  @MainActor private static var cache: [String: AttributedString] = [:]

  @MainActor public static func code(_ code: String, language: String?) -> AttributedString {
    let key = (language ?? "") + "\u{0}" + code
    if let hit = cache[key] { return hit }
    if cache.count > 2000 { cache.removeAll() }
    let out = colored(code, language: language)
    cache[key] = out
    return out
  }

  static func colored(_ code: String, language: String?) -> AttributedString {
    var out = AttributedString(code)
    for t in Highlight.tokens(code, language: language) {
      let utf16 = code.utf16
      guard let lo = utf16.index(utf16.startIndex, offsetBy: t.location, limitedBy: utf16.endIndex),
            let hi = utf16.index(lo, offsetBy: t.length, limitedBy: utf16.endIndex),
            let a = AttributedString.Index(lo, within: out), let b = AttributedString.Index(hi, within: out) else { continue }
      out[a..<b].foregroundColor = Ink.token(t.kind)
      if t.kind == .comment { out[a..<b].font = Font.mono(12).italic() }
    }
    return out
  }
}

// A fenced block: its language, a copy button, the code colored and scrolled sideways rather than wrapped.
// Off for an offscreen render (ImageRenderer draws no scroll view's content).
public struct CodeScrollsKey: EnvironmentKey { public static let defaultValue = true }
public extension EnvironmentValues {
  var codeScrolls: Bool {
    get { self[CodeScrollsKey.self] }
    set { self[CodeScrollsKey.self] = newValue }
  }
}

public struct CodeBlock: View {
  @Environment(\.codeScrolls) private var scrolls
  var code: String
  var language: String?
  var size: CGFloat
  @State private var copied = false

  public init(_ code: String, language: String?, size: CGFloat = 12) {
    self.code = code
    self.language = language
    self.size = size
  }

  public var body: some View {
    let lang = Highlight.language(language, code)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(language ?? lang ?? tr("texte")).font(.mono(10.5, .medium)).foregroundStyle(Ink.faint)
        Spacer()
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(code, forType: .string)
          copied = true
          Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
        } label: {
          Label(copied ? tr("Copié") : tr("Copier"), systemImage: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11))
            .foregroundStyle(copied ? Ink.green : Ink.faint)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 12).frame(height: 28)
      .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
      let text = Text(Colorize.code(code, language: lang)).font(.mono(size)).lineSpacing(3).textSelection(.enabled)
        .padding(.horizontal, 12).padding(.vertical, 10)
      // A horizontal scroll view per block is costly in a long conversation: only for lines that would wrap.
      if scrolls, code.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0.count > 88 }) {
        ScrollView(.horizontal) { text.fixedSize(horizontal: true, vertical: false) }.scrollIndicators(.automatic)
      } else {
        text.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Ink.side))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Ink.line))
  }
}

// Markdown as the agents write it, set for reading: a comfortable size and line height, airy paragraphs, real lists
// with hanging indents, quotes and tables, code in the terminal font.
public struct MarkdownView: View {
  var text: String
  var size: CGFloat
  public init(_ text: String, size: CGFloat = 13.5) {
    self.text = text
    self.size = size
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: size * 0.85) {
      ForEach(Array(MarkdownCache.blocks(text).enumerated()), id: \.offset) { i, block in
        switch block {
        case .text(let s):
          prose(s)
        case .heading(let level, let s):
          Text(Self.inline(s, size: size))
            .font(.system(size: level == 1 ? size + 5 : level == 2 ? size + 3 : size + 1, weight: .semibold))
            .tracking(-0.2).foregroundStyle(Ink.bright).textSelection(.enabled)
            .padding(.top, i == 0 ? 0 : size * 0.5)
        case .list(let items):
          VStack(alignment: .leading, spacing: size * 0.35) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                  if let marker = item.marker {
                    Text(marker).font(.system(size: size, weight: .medium).monospacedDigit()).foregroundStyle(Ink.muted)
                  } else {
                    Text(item.depth == 0 ? "•" : "◦").font(.system(size: size, weight: .bold)).foregroundStyle(Ink.faint)
                  }
                }
                .frame(minWidth: item.marker == nil ? 10 : 18, alignment: .trailing)
                prose(item.text)
              }
              .padding(.leading, CGFloat(item.depth) * 20)
            }
          }
        case .quote(let s):
          HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1.5).fill(Ink.line).frame(width: 3)
            prose(s).foregroundStyle(Ink.muted)
          }
          .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows):
          TableBlock(header: header, rows: rows, size: size)
        case .code(let language, let code):
          CodeBlock(code, language: language)
        case .rule:
          Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 4)
        }
      }
    }
  }

  private func prose(_ s: String) -> some View {
    Text(Self.inline(s, size: size)).font(.system(size: size)).lineSpacing(size * 0.42)
      .foregroundStyle(Ink.text).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  // Inline markdown: bold brighter, `code` in the terminal font on a soft fill, links in the accent.
  public static func inline(_ s: String, size: CGFloat = 13.5) -> AttributedString {
    MarkdownCache.inline(s, size: size) { styled(s, size: size) }
  }

  static func styled(_ s: String, size: CGFloat) -> AttributedString {
    var out = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    for run in out.runs {
      let intent = run.inlinePresentationIntent ?? []
      if intent.contains(.code) {
        out[run.range].font = Font.mono(size - 1.5)
        out[run.range].foregroundColor = Ink.bright
        out[run.range].backgroundColor = Ink.fill
      } else if intent.contains(.stronglyEmphasized) {
        out[run.range].foregroundColor = Ink.bright
        out[run.range].font = Font.system(size: size, weight: .semibold)
      }
      if run.link != nil {
        out[run.range].foregroundColor = Ink.blueLight
      }
    }
    return out
  }
}

struct TableBlock: View {
  @Environment(\.codeScrolls) private var scrolls
  var header: [String]
  var rows: [[String]]
  var size: CGFloat

  // Column widths measured once from the text (CoreText, cached), so the table lays out in one pass: a Grid
  // measured every cell several times, 20 to 30 ms for a 20-row table in a conversation.
  @MainActor private static var widthCache: [String: [CGFloat]] = [:]

  @MainActor private func widths() -> [CGFloat] {
    let columns = max(header.count, rows.map(\.count).max() ?? 0)
    let key = "\(size)|" + header.joined(separator: "\u{1}") + "|" + rows.map { $0.joined(separator: "\u{1}") }.joined(separator: "\u{2}")
    if let w = Self.widthCache[key] { return w }
    let body = NSFont.systemFont(ofSize: size - 1), bold = NSFont.systemFont(ofSize: size - 1, weight: .semibold)
    func width(_ s: String, _ font: NSFont) -> CGFloat {
      let plain = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
      return ceil((plain as NSString).size(withAttributes: [.font: font]).width)
    }
    let w = (0..<columns).map { c -> CGFloat in
      var m = header.indices.contains(c) ? width(header[c], bold) : 0
      for r in rows where r.indices.contains(c) { m = max(m, width(r[c], body)) }
      return min(320, max(40, m)) + 20 + 4 // padding, and room for inline code backgrounds
    }
    if Self.widthCache.count > 500 { Self.widthCache.removeAll() }
    Self.widthCache[key] = w
    return w
  }

  var body: some View {
    let w = widths()
    let table = VStack(alignment: .leading, spacing: 0) {
      row(header, widths: w, head: true).background(Ink.fill)
      ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
        Rectangle().fill(Ink.line).frame(width: w.reduce(0, +), height: 1)
        row(r, widths: w, head: false)
      }
    }
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.line))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    if scrolls && w.reduce(0, +) > 712 { ScrollView(.horizontal) { table }.scrollIndicators(.never) } else { table }
  }

  private func row(_ cells: [String], widths: [CGFloat], head: Bool) -> some View {
    HStack(alignment: .top, spacing: 0) {
      ForEach(widths.indices, id: \.self) { c in
        Text(MarkdownView.inline(cells.indices.contains(c) ? cells[c] : "", size: size - 1))
          .font(.system(size: size - 1, weight: head ? .semibold : .regular))
          .foregroundStyle(head ? Ink.bright : Ink.text)
          .padding(.horizontal, 10).padding(.vertical, 7)
          .frame(width: widths[c], alignment: .leading)
      }
    }
    .textSelection(.enabled)
  }
}

// Parsed markdown, kept: a message is parsed once, not on every redraw.
@MainActor
enum MarkdownCache {
  private static var blockCache: [String: [MarkdownBlock]] = [:]
  private static var inlineCache: [String: AttributedString] = [:]

  static func blocks(_ text: String) -> [MarkdownBlock] {
    if let b = blockCache[text] { return b }
    if blockCache.count > 4000 { blockCache.removeAll() }
    let b = Markdown.blocks(text)
    blockCache[text] = b
    return b
  }

  static func inline(_ s: String, size: CGFloat, make: () -> AttributedString) -> AttributedString {
    let key = "\(size)|\(s)"
    if let a = inlineCache[key] { return a }
    if inlineCache.count > 8000 { inlineCache.removeAll() }
    let a = make()
    inlineCache[key] = a
    return a
  }
}
