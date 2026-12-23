import InboxCore
import InboxUI
import SwiftUI

struct PanelView: View {
  @ObservedObject var model: Model
  @FocusState private var searchFocused: Bool
  @Namespace private var ns

  var body: some View {
    VStack(spacing: 0) {
      search
      scopes
      HStack(spacing: 0) {
        TopicList(model: model, ns: ns)
          .frame(width: 404)
          .background(Ink.side)
        Rectangle().fill(Ink.line).frame(width: 1)
        ZStack {
          if let t = model.selected {
            DetailView(model: model, topic: t).id(t.id)
          } else {
            EmptyState(model: model)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The detail swaps at once (only on a new selection, so its own animations, the live dots, keep running): an
        // entrance animation per ticket stutters when ↑↓ runs through several.
        .transaction(value: model.selected?.id) { $0.animation = nil }
      }
      .frame(maxHeight: .infinity)
      ActionBar(model: model)
    }
    .overlay(alignment: .topLeading) {
      if model.suggesting {
        SuggestionList(model: model)
          .padding(.leading, 46).padding(.top, 54)
          .transition(.opacity.combined(with: .offset(y: -4)))
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if model.menuOpen {
        Palette(model: model)
          .padding(.trailing, 10).padding(.bottom, 54)
          .transition(.scale(scale: 0.95, anchor: .bottomTrailing).combined(with: .opacity))
      }
    }
    .foregroundStyle(Ink.text)
    .onChange(of: model.focusToken) { searchFocused = true }
    .onAppear { searchFocused = true }
  }

  private var search: some View {
    HStack(spacing: 14) {
      Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(Ink.muted)
      TextField("", text: $model.query, prompt: Text(tr("Chercher, ou filtrer : agent:  notion:  pr:  is:")).foregroundColor(Ink.faint))
        .textFieldStyle(.plain)
        .font(.system(size: 18))
        .foregroundStyle(Ink.bright)
        .focused($searchFocused)
        .onChange(of: model.query) { model.queryChanged() }
      if model.query.isEmpty {
        HStack(spacing: 6) { Kbd("⇥"); Text(tr("combinaisons")).font(.system(size: 11.5)).foregroundStyle(Ink.faint) }
          .transition(.opacity)
      }
      if !model.query.isEmpty {
        Button { model.query = "" } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(Ink.faint)
        }
        .buttonStyle(.plain)
        .transition(.opacity)
      }
    }
    .padding(.horizontal, 20)
    .frame(height: 62)
    .animation(.snappy(duration: 0.15), value: model.query.isEmpty)
  }

  private var scopes: some View {
    HStack {
      HStack(spacing: 2) {
        ForEach(Tab.allCases) { tab in
          let on = model.tab == tab
          Button {
            withAnimation(.snappy(duration: 0.22)) { model.tab = tab }
          } label: {
            HStack(spacing: 7) {
              Text(tab.label).font(.system(size: 12.5, weight: .medium))
              Text(verbatim: "\(model.count(tab))").font(.mono(10.5, .medium)).foregroundStyle(on ? Ink.blueLight : Ink.faint)
            }
            .padding(.horizontal, 11).frame(height: 26)
            .foregroundStyle(on ? Ink.bright : Ink.soft)
            .background {
              if on {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.fillStrong)
                  .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                  .matchedGeometryEffect(id: "scope", in: ns)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(3)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Ink.fill))
      Spacer(minLength: 12)
      let terms = model.search.terms
      if terms.isEmpty {
        Button { model.newTicket() } label: {
          HStack(spacing: 6) {
            Text(tr("Nouveau ticket")).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.muted)
            Kbd("⌘N")
          }
        }
        .buttonStyle(.plain)
        .help(tr("Un titre crée le ticket dans Notion ; un texte collé est découpé en tickets par un agent"))
        .padding(.trailing, 8)
        HStack(spacing: 5) { Kbd("⌘1"); Text("…").foregroundStyle(Ink.faint); Kbd("⌘5") }
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(terms, id: \.text) { term in FilterChip(term: term) { model.remove(term) } }
          }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: 420)
        .fixedSize(horizontal: true, vertical: false)
        if model.queueable > 0 {
          Button { model.pilot() } label: {
            HStack(spacing: 6) {
              Text(tr("Dépiler %d", model.queueable)).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.blueLight)
              Kbd("⇧⌘D")
            }
          }
          .buttonStyle(.plain)
          .help(tr("Un pilote dans l’IDE traite ces tickets un par un, avec un agent par ticket"))
        }
      }
    }
    .padding(.horizontal, 14)
    .frame(height: 44)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
    .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
  }
}

// MARK: small pieces



// A dot that breathes while an agent waits or works.

struct HoverButtonStyle: ButtonStyle {
  var radius: CGFloat = 8
  func makeBody(configuration: Configuration) -> some View {
    HoverBody(configuration: configuration, radius: radius)
  }
  private struct HoverBody: View {
    let configuration: Configuration
    let radius: CGFloat
    @State private var hover = false
    var body: some View {
      configuration.label
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? Ink.fill : .clear))
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(.snappy(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }
  }
}

// MARK: list

struct TopicList: View {
  @ObservedObject var model: Model
  var ns: Namespace.ID

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(model.sections) { sec in
            header(sec)
            ForEach(sec.folded ? [] : sec.items) { t in
              TopicRow(topic: t, selected: t.id == model.selected?.id, pr: model.matchedPR(t), line: model.line(t), ns: ns)
                .id(t.id)
                .onTapGesture(count: 2) { model.select(t.id); model.primary() }
                .simultaneousGesture(TapGesture().onEnded {
                  model.select(t.id)
                  model.focusToken += 1
                })
                .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity.combined(with: .scale(scale: 0.96))))
            }
          }
          if model.flat.isEmpty && !model.query.isEmpty {
            VStack(spacing: 6) {
              Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(Ink.faint)
              Text(tr("Aucun ticket ne correspond")).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.soft)
              Text(model.search.terms.isEmpty ? tr("Cherche un titre, un id ou un numéro de PR.")
                   : tr("Retire un filtre, ou ⇥ sur un champ vide pour les combinaisons."))
                .font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
          }
        }
        .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 10)
      }
      .scrollIndicators(.never)
      .onChange(of: model.selected?.id) { _, id in
        if let id { withAnimation(.snappy(duration: 0.18)) { proxy.scrollTo(id) } }
      }
    }
  }

  private func header(_ sec: ListSection) -> some View {
    HStack(spacing: 8) {
      Text(sec.label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted)
      Text(verbatim: "\(sec.items.count)").font(.mono(11, .medium)).foregroundStyle(Ink.faint)
      if sec.id == "ball-\(Ball.later.rawValue)" && model.query.isEmpty {
        Button { withAnimation(.snappy(duration: 0.2)) { model.laterOpen.toggle() } } label: {
          Image(systemName: model.laterOpen ? "chevron.down" : "chevron.right").font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Ink.faint).frame(width: 18, height: 18)
        }
        .buttonStyle(HoverButtonStyle(radius: 5))
      }
      Spacer()
      if sec.id == "ball-\(Ball.me.rawValue)" && sec.items.contains(where: \.unread) {
        Button { model.perform(key: "⇧⌘R") } label: {
          HStack(spacing: 6) { Text(tr("Tout lu")).font(.system(size: 11.5, weight: .medium)); Kbd("⇧⌘R") }
            .foregroundStyle(Ink.muted).padding(.horizontal, 6).frame(height: 22)
        }
        .buttonStyle(HoverButtonStyle(radius: 6))
      }
    }
    .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
  }
}

struct TopicRow: View {
  var topic: Topic
  var selected: Bool
  var pr: PR? = nil // shown when the search found the ticket through this PR
  var line: String? = nil // why it is in its lane (BallRules), in place of the Notion status
  var ns: Namespace.ID
  @State private var hover = false

  var body: some View {
    // As in the IDE: the unread dot in its own column (no per-row kind icon, the same on nearly every row).
    HStack(spacing: 10) {
      Circle().fill(topic.unread ? Ink.blue : .clear).frame(width: 7, height: 7)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 7) {
          Text(topic.bareTitle)
            .font(.system(size: 13.5, weight: topic.unread ? .semibold : .regular))
            .foregroundStyle(topic.unread || selected ? Ink.bright : Ink.text)
            .lineLimit(1)
        }
        HStack(spacing: 6) {
          if let tag = topic.tag { TagChip(tag: tag) }
          Text(verbatim: "#\(topic.id)").font(.mono(11))
          if let line { Text("·"); Text(line).lineLimit(1) }
          else if !topic.notionStatus.isEmpty { Text("·"); Text(topic.notionStatus).lineLimit(1) }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Ink.muted)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .trailing, spacing: 5) {
        Text(Clock.age(topic.minutes)).font(.mono(11)).foregroundStyle(topic.stale ? Ink.amber : Ink.faint)
        if let pr {
          Text(verbatim: "PR #\(pr.number)").font(.mono(10.5, .semibold)).foregroundStyle(Ink.green)
        } else if let b = topic.best {
          let look = RankLook(rank: b.rank)
          HStack(spacing: 5) {
            LiveDot(color: look.color, live: look.live)
            Text(look.label).font(.system(size: 11, weight: .medium)).foregroundStyle(look.color)
          }
        }
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 50)
    .background {
      if selected {
        // As in the IDE: a neutral fill and a short accent bar, no blue wash.
        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.fillStrong)
          .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1).fill(Ink.blue).frame(width: 2, height: 20) }
          .matchedGeometryEffect(id: "selection", in: ns)
      } else if hover {
        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.fill)
      }
    }
    .contentShape(Rectangle())
    .onHover { hover = $0 }
  }
}

struct EmptyState: View {
  @ObservedObject var model: Model
  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "checkmark.seal").font(.system(size: 30, weight: .light)).foregroundStyle(Ink.green)
      Text(tr("Inbox à zéro")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.bright)
      Text(tr("Rien ne t’attend. Le poller veille.")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: detail

struct DetailView: View {
  @ObservedObject var model: Model
  var topic: Topic

  var body: some View {
    let next = NextStep.of(topic)
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        header
        SummaryCard(summary: model.summaries[topic.id], unread: topic.unread)
        NextCard(step: next) { model.primary() }
        activity
        if !topic.prs.isEmpty { prs }
      }
      .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 26)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(.never)
    .task(id: topic.id) {
      for await s in Summaries.watch(topic.id) { model.summaries[topic.id] = s }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(verbatim: "#\(topic.id)").font(.mono(12)).foregroundStyle(Ink.muted)
        if let tag = topic.tag { TagChip(tag: tag) }
        if let parent = topic.parent {
          Text(verbatim: "↳ \(parent)").font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1).help(tr("Ticket parent : %@", parent))
        }
        if let by = topic.by, !by.isEmpty {
          Text(tr("par %@", by.joined(separator: ", "))).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
            .help(tr("Sur le ticket : %@", (topic.people ?? by).joined(separator: ", ")))
        }
        Spacer()
        Button { model.perform(key: "⌘O") } label: {
          HStack(spacing: 6) {
            Text("Notion").font(.system(size: 12, weight: .medium))
            Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .bold))
            Kbd("⌘O")
          }
          .foregroundStyle(Ink.blueLight).padding(.horizontal, 7).frame(height: 24)
        }
        .buttonStyle(HoverButtonStyle(radius: 6))
      }
      Text(topic.bareTitle)
        .font(.system(size: 22, weight: .semibold)).kerning(-0.3)
        .foregroundStyle(Ink.bright)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
      HStack(spacing: 10) {
        if !topic.notionStatus.isEmpty {
          HStack(spacing: 6) {
            Circle().fill(Ink.status(topic.notionStatus)).frame(width: 7, height: 7)
            Text(topic.notionStatus).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.text)
          }
          .padding(.horizontal, 9).frame(height: 22)
          .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Ink.fill))
        }
        Text(stateLabel).font(.system(size: 12)).foregroundStyle(Ink.muted)
        Text("·").foregroundStyle(Ink.faint)
        Text(Clock.relative(topic.minutes)).font(.system(size: 12)).foregroundStyle(Ink.muted)
        if topic.muted { Text(tr("· auteur en sourdine")).font(.system(size: 12)).foregroundStyle(Ink.muted) }
      }
    }
  }

  private var stateLabel: String {
    switch topic.state {
    case "doing": return tr("En cours")
    case "done": return tr("Terminé")
    case "ignored": return tr("Ignoré")
    default: return tr("À faire")
    }
  }

  private var activity: some View {
    let items = model.activity(topic)
    return VStack(alignment: .leading, spacing: 10) {
      Text(tr("Activité")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.soft)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(items.enumerated()), id: \.element.id) { i, a in
          ActivityRow(item: a, last: i == items.count - 1) {
            if let ag = a.agent { model.openAgent(topic, ag) }
          }
        }
      }
    }
  }

  private var prs: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(tr("Pull requests")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.soft)
      ForEach(topic.prs, id: \.self) { pr in
        PRRow(pr: pr) { model.openURL(pr.url) }
      }
    }
  }
}

struct NextCard: View {
  var step: NextStep
  var action: () -> Void
  @State private var hover = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let c = Ink.tone(step.tone)
    let light = scheme == .light
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 7) {
          // The card stays neutral, the state shows on this dot only.
          if step.tone != .neutral { LiveDot(color: c, live: step.tone == .amber || step.tone == .cyan) }
          Text(step.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.bright).lineLimit(2)
        }
        Text(step.subtitle).font(.system(size: 12)).foregroundStyle(Ink.soft).lineLimit(2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: action) {
        HStack(spacing: 8) {
          Text(step.button).font(.system(size: 12.5, weight: .semibold))
          Image(systemName: "return").font(.system(size: 10, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(step.tone == .neutral ? Ink.bright : Ink.onAccent)
        .padding(.horizontal, 13).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(step.tone == .neutral ? Ink.fillStrong : Ink.blue))
        .brightness(hover ? 0.05 : 0)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hover = $0 }
    }
    .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 14)
    // Light lifts the card with a soft shadow; dark with a lighter surface, a hairline and a top highlight.
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised)
      .shadow(color: .black.opacity(light ? 0.06 : 0), radius: 1, y: 1)
      .shadow(color: .black.opacity(light ? 0.05 : 0), radius: 12, y: 6))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.line))
    .overlay(alignment: .top) {
      if !light { Rectangle().fill(.white.opacity(0.05)).frame(height: 1).padding(.horizontal, 12).padding(.top, 0.5) }
    }
  }
}


// MARK: bottom bar and palette

struct ActionBar: View {
  @ObservedObject var model: Model

  var body: some View {
    HStack {
      status
      Spacer()
      if let n = model.next {
        Button { model.primary() } label: {
          HStack(spacing: 8) { Text(n.button).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.bright); Kbd("↵") }
            .padding(.horizontal, 10).frame(height: 30)
        }
        .buttonStyle(HoverButtonStyle(radius: 7))
        Rectangle().fill(Ink.line).frame(width: 1, height: 16)
        Button { model.toggleMenu() } label: {
          HStack(spacing: 8) { Text(tr("Actions")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.text); Kbd("⌘K") }
            .padding(.horizontal, 10).frame(height: 30)
        }
        .buttonStyle(HoverButtonStyle(radius: 7))
      }
    }
    .padding(.leading, 16).padding(.trailing, 8)
    .frame(height: 46)
    .background(Ink.bar)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
  }

  @ViewBuilder private var status: some View {
    if let toast = model.toast {
      line(Ink.green, toast, Ink.bright).transition(.opacity.combined(with: .offset(y: 4))).id(toast)
    } else if let err = model.loadError {
      line(Ink.red, err, Ink.red)
    } else if let m = model.pollMinutes, m >= 3 {
      line(Ink.amber, tr("Poller arrêté depuis %@ : ./service.sh status", Clock.age(m)), Ink.amber)
    } else {
      line(Ink.green, tr("À jour · %@ pour revenir", model.hotkeyLabel.trimmingCharacters(in: .whitespaces)), Ink.muted)
    }
  }

  private func line(_ dot: Color, _ text: String, _ color: Color) -> some View {
    HStack(spacing: 8) {
      Circle().fill(dot).frame(width: 7, height: 7).background(Circle().fill(dot.opacity(0.18)).frame(width: 13, height: 13))
      Text(text).font(.system(size: 12)).foregroundStyle(color).lineLimit(1)
    }
  }
}

struct Palette: View {
  @ObservedObject var model: Model
  @FocusState private var focused: Bool

  var body: some View {
    let actions = model.filteredActions
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "command").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
        TextField("", text: $model.menuQuery, prompt: Text(tr("Filtrer les actions…")).foregroundColor(Ink.faint))
          .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Ink.bright)
          .focused($focused)
          .onChange(of: model.menuQuery) { model.menuIndex = 0 }
        Text(verbatim: "#\(model.selected?.id ?? 0)").font(.mono(11)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 12).frame(height: 40)
      .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
            if i == 0 || actions[i - 1].group != a.group {
              Text(tr(a.group)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
                .padding(.horizontal, 8).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 4)
            }
            Button(action: a.perform) {
              HStack(spacing: 10) {
                Image(systemName: a.symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
                  .foregroundStyle(a.danger ? Ink.red : Ink.soft)
                Text(a.label).font(.system(size: 13)).foregroundStyle(a.danger ? Ink.red : Ink.bright)
                Spacer()
                if !a.key.isEmpty { Kbd(a.key) }
              }
              .padding(.horizontal, 8).frame(height: 32)
              .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(i == model.menuIndex ? Ink.highlight : .clear))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { if $0 { model.menuIndex = i } }
          }
          if actions.isEmpty {
            Text(tr("Aucune action")).font(.system(size: 12.5)).foregroundStyle(Ink.muted).padding(12)
          }
        }
        .padding(6)
      }
      .frame(maxHeight: 360)
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: 330)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Ink.text.opacity(0.13)))
    .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
    .onAppear { focused = true }
  }
}

// MARK: search filters

struct FilterChip: View {
  var term: SearchQuery.Term
  var remove: () -> Void
  var body: some View {
    HStack(spacing: 5) {
      Text(term.text).font(.mono(11, .medium)).foregroundStyle(term.negated ? Ink.red : Ink.blueLight)
      Button(action: remove) {
        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted)
          .frame(width: 14, height: 14).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, 8).padding(.trailing, 4).frame(height: 22)
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill((term.negated ? Ink.red : Ink.blue).opacity(0.12)))
  }
}

struct SuggestionList: View {
  @ObservedObject var model: Model
  var body: some View {
    let items = model.suggestions
    VStack(alignment: .leading, spacing: 1) {
      Text(model.presetsOpen ? tr("Combinaisons") : tr("Filtres")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.faint)
        .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 4)
      ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
        Button { model.accept(s) } label: {
          HStack(spacing: 12) {
            if model.presetsOpen {
              Text(s.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.bright)
              Spacer()
              Text(s.hint).font(.mono(11.5)).foregroundStyle(Ink.blueLight)
            } else {
              Text(s.label).font(.mono(12.5, .medium)).foregroundStyle(Ink.bright)
              Spacer()
              Text(s.hint).font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
          }
          .padding(.horizontal, 8).frame(height: 30)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(i == model.suggestIndex ? Ink.highlight : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { model.suggestIndex = i } }
      }
      HStack(spacing: 6) {
        Kbd("⇥"); Text(tr("compléter")).foregroundStyle(Ink.faint)
        Kbd("↑↓"); Text(tr("choisir")).foregroundStyle(Ink.faint)
        Kbd("esc"); Text(tr("fermer")).foregroundStyle(Ink.faint)
      }
      .font(.system(size: 11)).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
    }
    .padding(6)
    .frame(width: 400)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.raised))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.text.opacity(0.12)))
    .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
  }
}
