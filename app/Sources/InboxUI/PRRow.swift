import InboxCore
import SwiftUI

// A ticket's PR as one row, the same in the panel and the IDE: number, title, then its status in words, colored only
// where it needs the user (checks failing, changes asked), and a live dot while a PR watch loop follows it.
public struct PRRow: View {
  var pr: PR
  var compact: Bool
  var open: () -> Void
  @State private var hover = false

  public init(pr: PR, compact: Bool = false, open: @escaping () -> Void) {
    self.pr = pr
    self.compact = compact
    self.open = open
  }

  public var body: some View {
    Button(action: open) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(stateColor).frame(width: 14)
          Text(verbatim: "#\(pr.number)").font(.mono(12, .medium)).foregroundStyle(Ink.bright)
          Text(pr.title ?? repo).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if pr.loop == true {
            LiveDot(color: Ink.cyan, live: true).help(pr.loopEvent.map { tr("Suivie en direct · dernier événement : %@", $0) } ?? tr("Suivie en direct"))
          }
        }
        HStack(spacing: 6) {
          if let s = pr.stateLabel { Text(s).foregroundStyle(Ink.muted) }
          if pr.state == "open" {
            switch pr.checks {
            case "fail": dot; Text(tr("checks en échec")).foregroundStyle(Ink.red)
            case "pending": dot; Text(tr("checks en cours")).foregroundStyle(Ink.muted)
            case "pass": dot; Text(tr("checks ✓")).foregroundStyle(Ink.muted)
            default: EmptyView()
            }
            if let r = pr.reviewLabel { dot; Text(r).foregroundStyle(pr.review == "changes" ? Ink.amber : Ink.muted) }
          }
          if pr.loop == true { dot; Text(tr("suivie")).foregroundStyle(Ink.muted) }
        }
        .font(.system(size: 11.5))
        .padding(.leading, 22)
        .lineLimit(1)
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fill : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(pr.url)
  }

  private var dot: some View { Text("·").foregroundStyle(Ink.faint) }

  private var icon: String {
    switch pr.state {
    case "merged": return "arrow.triangle.merge"
    case "closed": return "xmark.circle"
    default: return "arrow.triangle.pull"
    }
  }

  private var stateColor: Color {
    if pr.state == "open" && pr.checks == "fail" { return Ink.red }
    switch pr.state {
    case "merged": return Ink.green
    default: return Ink.muted
    }
  }

  private var repo: String {
    pr.url.replacingOccurrences(of: "https://github.com/", with: "").components(separatedBy: "/pull/").first ?? pr.url
  }
}

// The same row while a ticket has no PR yet: why, in its branch's terms (« fix/x · 2 commits en local »), on PRRow's
// grid, so the place the user looks for the PR answers instead of staying empty.
public struct NoPRRow: View {
  var detail: String?
  public init(detail: String?) { self.detail = detail }
  public var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.triangle.pull").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint).frame(width: 14)
        Text(tr("Pas encore de PR")).font(.system(size: 12.5)).foregroundStyle(Ink.text).lineLimit(1)
      }
      if let detail {
        Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle).padding(.leading, 22)
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .help(detail ?? "")
  }
}
