import InboxCore
import SwiftUI

// The ticket's history and summary views, shared by the panel and the IDE.

// An agent's look from its rank (the feed's agents): label, color, and whether its dot breathes.
public struct RankLook {
  public var label: String
  public var color: Color
  public var live: Bool // pulses: waiting or working

  public init(rank: Int) {
    switch rank {
    case 5: self.init(AgentState.needsOk.head, Ink.amber, live: true)
    case 4: self.init(AgentState.failed.head, Ink.red, live: false)
    case 3: self.init(AgentState.working.head, Ink.cyan, live: true)
    case 2: self.init(AgentState.open.head, Ink.soft, live: false)
    default: self.init(AgentState.paused.head, Ink.soft, live: false)
    }
  }

  public init(_ label: String, _ color: Color, live: Bool) { self.label = label; self.color = color; self.live = live }
}

public struct KindIcon: View {
  var kind: String
  var size: CGFloat = 28
  public init(kind: String, size: CGFloat = 28) { self.kind = kind; self.size = size }
  public var body: some View {
    Image(systemName: Ink.kind(kind).symbol)
      .font(.system(size: size * 0.43, weight: .semibold))
      .foregroundStyle(Ink.muted)
      .frame(width: size, height: size)
      .background(Circle().fill(Ink.fillStrong))
  }
}

// One line of a ticket's history, a timeline step: its kind's icon, headline, time, and a comment's text.
public struct ActivityRow: View {
  var item: Activity
  var last: Bool
  var marks: [Notice]
  var open: () -> Void
  @State private var hover = false
  public init(item: Activity, last: Bool, marks: [Notice] = [], open: @escaping () -> Void) {
    self.item = item; self.last = last; self.marks = marks; self.open = open
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(spacing: 4) {
        KindIcon(kind: item.kind, size: 22)
        Rectangle().fill(last ? .clear : Ink.line).frame(width: 1).frame(maxHeight: .infinity)
      }
      .frame(width: 22)
      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.headline).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text).lineLimit(2)
          if let ag = item.agent {
            let look = RankLook(rank: ag.rank)
            LiveDot(color: look.color, live: look.live)
            if hover { Text(tr("Ouvrir dans l’IDE →")).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Ink.blueLight) }
          }
          Spacer(minLength: 8)
          Text(Clock.ago(item.date)).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        }
        .padding(.top, 3)
        if let body = item.body {
          Text(body).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Ink.text)
            .lineLimit(8)
            .textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Ink.fill))
        }
        ForEach(marks) { NoticeMark(notice: $0) }
      }
      .padding(.bottom, last ? 0 : 14)
    }
    .contentShape(Rectangle())
    .onHover { hover = $0 && item.agent != nil }
    .onTapGesture { open() }
  }
}

// A notification's mark under the step that set it off: where it went and when; a click shows what it said.
public struct NoticeMark: View {
  var notice: Notice
  @State private var open = false
  public init(notice: Notice) { self.notice = notice }
  public var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
        HStack(spacing: 5) {
          Image(systemName: notice.mac.hasPrefix("failed") ? "bell.slash" : "bell").font(.system(size: 10, weight: .semibold))
          Text(verbatim: notice.mark).font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(notice.mac.hasPrefix("failed") ? Ink.red : Ink.blueLight)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Capsule().fill(Ink.fill))
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .help(tr("Ce que la notification a dit"))
      if open {
        Text(notice.title + (notice.body.isEmpty ? "" : "\n" + notice.body)).font(.system(size: 12)).foregroundStyle(Ink.muted)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// The ticket's summary: 2 to 4 sentences on what it asks and where it stands, then what changed since the user's last
// visit (only while the ticket is unread). Written by the engine; "Résumé en cours…" while it writes a new one.
public struct SummaryCard: View {
  var summary: TopicSummary?
  var unread: Bool
  public init(summary: TopicSummary?, unread: Bool) { self.summary = summary; self.unread = unread }
  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "text.alignleft").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
        Text(tr("Résumé")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.faint)
        if summary?.pending != false {
          ProgressView().controlSize(.mini)
          Text(summary?.summary == nil ? tr("en cours…") : tr("mise à jour…")).font(.system(size: 11.5)).foregroundStyle(Ink.faint)
        }
      }
      if let text = summary?.summary {
        Text(text).font(.system(size: 13)).lineSpacing(3.5).foregroundStyle(Ink.text)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      } else if summary?.pending == false || summary == nil {
        Text(tr("Pas de résumé : le moteur ne répond pas.")).font(.system(size: 12.5)).foregroundStyle(Ink.faint)
      }
      if unread, let since = summary?.since {
        // What is new: an accent bar on its left, no tinted box.
        VStack(alignment: .leading, spacing: 2) {
          Text(tr("Depuis ta dernière visite")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.blueLight)
          Text(since).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Ink.text)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.leading, 12).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1).fill(Ink.blue).frame(width: 2) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .animation(.easeOut(duration: 0.2), value: summary)
  }
}
