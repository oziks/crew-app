import AppKit
import CoreImage
import InboxCore
import InboxUI
import SwiftUI

// The settings, a tab of Crew (⌘, or the rail's gear). The look is kept by the apps (shared defaults), the links by
// the IDE (Store.defaults), the production check and the cleanup by the engine; the memories and the test browser's
// sites are the engine's too. On the left a slim list: a search, then the pages under their groups (InboxCore
// SettingsMap), the one shown marked; on the right that one page, as a ticket's: its title, sections under their labels,
// plain ruled rows, the name on the left and the value on the right, each value edited in place.
struct SettingsPage: View {
  @Bindable var model: IDEModel
  @State private var look = Appearance.current
  @State private var prod: [String: String] = [:]
  @State private var loaded = false
  @State private var error: String?
  @State private var memories: [EngineClient.Memory] = []
  @State private var sites: [EngineClient.Site] = []
  @State private var bases: [NotionStatuses.Database] = []
  @State private var basesError: String?
  @State private var uses: [AgentModels.Use] = []
  @State private var phone = PhoneState()
  @State private var phoneCode: PhoneCode?
  @State private var query = ""
  @State private var lastDays = "30" // the delay the switch puts back
  @State private var lastReviewer = CrewConfig.string("settings.github.rereview") ?? "" // the login the switch puts back
  @State private var aiLanguage = CrewConfig.string("aiLanguage") ?? "en" // the engine's default
  @AppStorage(Links.github.key, store: Store.defaults) private var githubLink = ""
  @AppStorage(Links.notion.key, store: Store.defaults) private var notionLink = ""

  private static var days: [(Int, String)] {
    L10n.isEnglish ? [(1, "M"), (2, "T"), (3, "W"), (4, "T"), (5, "F"), (6, "S"), (7, "S")]
      : [(1, "L"), (2, "M"), (3, "M"), (4, "J"), (5, "V"), (6, "S"), (7, "D")]
  }
  private static let every = ["5", "10", "15", "20", "30"]

  var page: SettingsMap.Page { SettingsMap.pages.first { $0.title == model.settingsPage } ?? SettingsMap.pages[0] }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Icon(.settings, size: 18, line: 1.45).foregroundStyle(Ink.muted)
        Text(tr("Réglages")).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.bright)
        Spacer(minLength: 12)
        if let error {
          HStack(spacing: 6) { Circle().fill(Ink.red).frame(width: 6, height: 6); Text(error).lineLimit(1) }
            .font(.system(size: 12)).foregroundStyle(Ink.red)
        }
      }
      .padding(.leading, 20).padding(.trailing, 14)
      .frame(height: 52)
      .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
      HStack(alignment: .top, spacing: 0) {
        pageList
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: 30) {
              Text(tr(page.title)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.bright).id(page.title)
              ForEach(page.sections, id: \.title) { section($0.title) }
            }
            .environment(\.settingsPageTitle, page.title)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 30).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
          }
          .scrollIndicators(.never)
          // A page or a section asked for from the palette (⌘K): its page opened, scrolled to it.
          .onAppear { reach(proxy) }
          .onChange(of: model.settingsAnchor) { reach(proxy) }
          // Another page opens at its top.
          .onChange(of: model.settingsPage) { _, p in if model.settingsAnchor == nil { proxy.scrollTo(p, anchor: .top) } }
        }
      }
      // A click beside a value being edited ends the edit, and keeps it.
      .background(Color.clear.contentShape(Rectangle()).onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) })
    }
    .task {
      do { prod = try await model.engine.settings(); loaded = true } catch { self.error = tr("Moteur injoignable : réglages du moteur en lecture seule") }
      if let d = prod["cleanup.days"], d != "0" { lastDays = d }
      if let r = prod["github.rereview"], !r.isEmpty { lastReviewer = r }
      memories = (try? await model.engine.memories()) ?? []
      sites = (try? await model.engine.sites()) ?? []
      uses = (try? await model.engine.models()) ?? []
    }
    .task(id: prod) {
      // Saved a moment after the last change, as the engine keeps them.
      guard loaded else { return }
      try? await Task.sleep(for: .milliseconds(600))
      guard !Task.isCancelled else { return }
      do { _ = try await model.engine.saveSettings(prod); error = nil }
      catch { self.error = error.localizedDescription }
    }
  }

  func reach(_ proxy: ScrollViewProxy) {
    guard let anchor = model.settingsAnchor else { return }
    if let p = SettingsMap.page(of: anchor) { model.settingsPage = p }
    DispatchQueue.main.async {
      proxy.scrollTo(anchor, anchor: .top)
      model.settingsAnchor = nil
    }
  }

  // The pages, a slim list as the rail's: a search on top, then each group's pages under its name; a click opens one.
  var pageList: some View {
    let found = SettingsMap.pages(matching: query).map(\.title)
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 7) {
        Icon(.search, size: 13, line: 1.6).foregroundStyle(Ink.faint)
        TextField("", text: $query, prompt: Text(tr("Chercher un réglage")).foregroundColor(Ink.faint))
          .textFieldStyle(.plain).font(.system(size: 12.5))
          .onSubmit { if let first = found.first { model.settingsPage = first } }
        if !query.isEmpty {
          Button { query = "" } label: { Icon(.x, size: 11, line: 1.8).foregroundStyle(Ink.faint) }.buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 8).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.fill))
            .padding(.bottom, 12)
      ForEach(SettingsMap.groups, id: \.title) { g in
        let pages = g.pages.filter { found.contains($0.title) }
        if !pages.isEmpty {
          Text(tr(g.title)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.faint)
            .padding(.horizontal, 10).padding(.top, g.title == SettingsMap.groups.first?.title ? 0 : 12).padding(.bottom, 4)
          ForEach(pages, id: \.title) { p in
            let on = model.settingsPage == p.title
            Button { model.settingsPage = p.title } label: {
              Text(tr(p.title)).font(.system(size: 13, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Ink.bright : Ink.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Ink.fill : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      if found.isEmpty {
        Text(tr("Aucun réglage")).font(.system(size: 12.5)).foregroundStyle(Ink.faint).padding(.horizontal, 10)
      }
      Spacer()
    }
    .frame(width: 188)
    .padding(.horizontal, 10).padding(.top, 16)
    .frame(maxHeight: .infinity, alignment: .top)
    .overlay(alignment: .trailing) { Rectangle().fill(Ink.line).frame(width: 1) }
  }

  @ViewBuilder func section(_ title: String) -> some View {
    switch title {
    case "Apparence": appearance
    case "Langue": language
    case "Liens": links
    case "Mise en prod": production
    case "Ce que tes agents retiennent": remembered
    case "Navigateur de test": browser
    case "Statuts Notion": statuses
    case "Modèle et effort": models
    case "Nettoyage": cleaning
    case "Revue après commit": rereview
    case "Téléphone": phoneSection
    default: EmptyView()
    }
  }

  // MARK: sections

  // After each new commit on a ticket's PR, the engine asks this login to review again (engine/prs.mjs); empty: never.
  var rereview: some View {
    let login = prod["github.rereview"] ?? ""
    let on = !login.isEmpty
    return SettingsSection("Revue après commit", note: tr("Chaque nouveau commit sur la PR d’un ticket (le tien ou celui d’un agent) redemande la revue. Vu au prochain passage du moteur sur la PR : en quelques minutes.")) {
      SettingsRow(tr("Redemander une revue"), detail: tr("À chaque nouveau commit sur une PR ouverte, hors brouillon")) {
        Toggle(tr("Redemander une revue"), isOn: Binding(get: { on }, set: { prod["github.rereview"] = $0 ? lastReviewer : "" }))
          .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Ink.blue)
      }
      SettingsRow(tr("À")) {
        InlineValue(model: model, key: "github.rereview", value: on ? login : lastReviewer, placeholder: "review-bot", width: 160, mono: true,
                    accept: { $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}(\[bot\])?$"#, options: .regularExpression) != nil }) { v in
          let v = v.isEmpty ? lastReviewer : v
          lastReviewer = v
          prod["github.rereview"] = v
        }
        .disabled(!on).opacity(on ? 1 : 0.45)
      }
    }
    .disabled(!loaded).opacity(loaded ? 1 : 0.5)
  }

  // Crew on the phone (engine/phone.mjs): on or off; on, the QR that opens the setup page with the pairing code beside
  // it, renewed when it expires; the phones paired, each removable.
  var phoneSection: some View {
    SettingsSection("Téléphone", note: tr("Ton téléphone, sur le même Wi‑Fi que ce Mac, voit ce qui t’attend avec son contexte et y répond : autorisations, questions, plans. Les cartes et les « toujours autoriser » restent ici. Éteint, rien n’écoute au-delà de ce Mac.")) {
      SettingsRow(tr("Crew sur le téléphone"), detail: phone.on ? (phone.address.map { tr("Sur le Wi‑Fi, à %@", $0) } ?? tr("Sur le Wi‑Fi")) : (phone.error ?? tr("Éteint"))) {
        Toggle(tr("Crew sur le téléphone"), isOn: Binding(get: { phone.on }, set: { on in
          Task { if let s = try? await model.engine.setPhone(on) { phone = s; phoneCode = nil; if on { await renewCode() } } }
        })).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Ink.blue)
      }
      if phone.on, let code = phoneCode {
        HStack(alignment: .top, spacing: 22) {
          if let qr = Self.qr(code.setupURL) {
            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 150, height: 150)
              .padding(10).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
          }
          VStack(alignment: .leading, spacing: 8) {
            Text(tr("1. Scanne le QR avec l’appareil photo : il ouvre la page d’installation (certificat, puis l’app).")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
            Text(tr("2. Dans l’app installée, entre ce code :")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
            Text(code.code).font(.system(size: 30, weight: .semibold, design: .monospaced)).kerning(6).foregroundStyle(Ink.bright).textSelection(.enabled)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
              let left = max(0, Int((code.expires ?? .now).timeIntervalSince(ctx.date)))
              Text(left > 0 ? tr("Valable encore %d:%02d, une seule fois", left / 60, left % 60) : tr("Expiré : un nouveau arrive…"))
                .font(.system(size: 11.5)).foregroundStyle(Ink.faint)
                .task(id: left == 0) { if left == 0 { await renewCode() } }
            }
            Text(code.setupURL).font(.mono(11)).foregroundStyle(Ink.faint).textSelection(.enabled)
          }
        }
        .padding(.vertical, 10)
      }
      ForEach(phone.phones) { p in
        SettingsRow(p.name, detail: tr("Appairé %@", Self.day(p.pairedAt)) + (p.seenAt.map { tr(" · vu %@", Self.day($0)) } ?? "")
                    + (p.notifies == true ? tr(" · notifications") : tr(" · sans notifications"))) {
          Button(tr("Retirer")) { Task { try? await model.engine.removePhone(p.id); phone = (try? await model.engine.phone()) ?? phone } }
            .buttonStyle(.borderless).foregroundStyle(Ink.red)
        }
      }
    }
    .task {
      phone = (try? await model.engine.phone()) ?? phone
      if phone.on { await renewCode() }
      // The list follows a pairing made on the phone.
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        if let s = try? await model.engine.phone(), s != phone { phone = s }
      }
    }
  }

  func renewCode() async { phoneCode = try? await model.engine.phoneCode() }

  static func qr(_ text: String) -> NSImage? {
    guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    f.setValue(Data(text.utf8), forKey: "inputMessage")
    f.setValue("M", forKey: "inputCorrectionLevel")
    guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
    let rep = NSCIImageRep(ciImage: out)
    let img = NSImage(size: rep.size); img.addRepresentation(rep)
    return img
  }

  static func day(_ iso: String) -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let d = f.date(from: iso) else { return "" }
    return d.formatted(Date.RelativeFormatStyle(presentation: .named, locale: L10n.locale))
      .replacingOccurrences(of: "dans ", with: "").replacingOccurrences(of: "in ", with: "")
  }

  // The cleanup (engine/cleanup.mjs): on or off, and its delay in days (0 in the engine: off).
  var cleaning: some View {
    let days = prod["cleanup.days"] ?? "30"
    let on = days != "0"
    return VStack(alignment: .leading, spacing: 30) {
      SettingsSection("Nettoyage", note: tr("Part : le worktree du ticket et les captures de ses agents. Reste : le ticket, sa page Notion et ses conversations. Un worktree avec des fichiers modifiés ou des commits non poussés est toujours gardé ; tes autres worktrees ne sont jamais touchés. Passage au démarrage du moteur, puis chaque jour.")) {
        SettingsRow(tr("Nettoyage automatique"), detail: tr("Libère le disque d’un ticket terminé ou ignoré, sans activité depuis")) {
          Toggle(tr("Nettoyage automatique"), isOn: Binding(get: { on }, set: { prod["cleanup.days"] = $0 ? lastDays : "0" }))
            .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Ink.blue)
        }
        SettingsRow(tr("Après")) {
          HStack(spacing: 6) {
            InlineValue(model: model, key: "cleanup.days", value: on ? days : lastDays, placeholder: "30", width: 70, mono: true,
                        accept: { $0.range(of: #"^[1-9]\d{0,3}$"#, options: .regularExpression) != nil }) { v in
              let v = v.isEmpty ? "30" : v
              lastDays = v
              prod["cleanup.days"] = v
            }
            Text(tr("jours")).font(.system(size: 12.5)).foregroundStyle(Ink.muted)
          }
          .disabled(!on).opacity(on ? 1 : 0.45)
        }
      }
      .disabled(!loaded).opacity(loaded ? 1 : 0.5)
    }
  }

  var appearance: some View {
    SettingsSection("Apparence") {
      SettingsRow(tr("Thème"), detail: tr("Pour le panneau et l’IDE")) {
        Picker(tr("Thème"), selection: $look) {
          ForEach(Appearance.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 230)
        .onChange(of: look) { _, new in Appearance.set(new) }
      }
    }
  }

  // The app's language, applied at once (AppLanguage); the agents', read by the engine when it starts an agent.
  var language: some View {
    SettingsSection("Langue", note: tr("La langue des agents vaut pour le prochain agent lancé ; ceux en cours gardent la leur.")) {
      SettingsRow(tr("Langue de l’app")) {
        languagePicker(tr("Langue de l’app"), Binding(get: { AppLanguage.shared.code }, set: { AppLanguage.shared.set($0) }))
      }
      SettingsRow(tr("Les agents te répondent en")) {
        languagePicker(tr("Les agents te répondent en"), Binding(get: { aiLanguage }, set: { aiLanguage = $0; CrewConfig.set("aiLanguage", $0) }))
      }
    }
  }

  // Each language in its own name, whatever the app's.
  func languagePicker(_ title: String, _ selection: Binding<String>) -> some View {
    Picker(title, selection: selection) {
      Text(verbatim: "Français").tag("fr")
      Text(verbatim: "English").tag("en")
    }
    .pickerStyle(.segmented).labelsHidden().frame(width: 230)
  }

  var links: some View {
    SettingsSection("Liens", note: tr("Les badges GitHub et Notion de la barre : chacun s’ouvre dans son onglet de Chrome, toujours le même. Vide : le lien par défaut.")) {
      SettingsRow(Links.github.name, mark: BrandMark.github) {
        InlineValue(model: model, key: Links.github.key, value: githubLink, placeholder: Links.github.fallback, width: 360) { Links.set(Links.github, $0) }
      }
      SettingsRow(Links.notion.name, mark: BrandMark.notion) {
        InlineValue(model: model, key: Links.notion.key, value: notionLink, placeholder: Links.notion.fallback, width: 360) { Links.set(Links.notion, $0) }
      }
    }
  }

  var production: some View {
    SettingsSection("Mise en prod", note: tr("Pour les rappels « en prod » : ces jours-là, à partir de cette heure, le moteur lit le commit servi en prod et rappelle chaque ticket dont les PR mergées y sont.")) {
      SettingsRow(tr("URL de version"), detail: tr("Vide : pas de rappel")) {
        InlineValue(model: model, key: "prod.url", value: prod["prod.url"] ?? "", placeholder: tr("Aucune"), width: 320) { prod["prod.url"] = $0 }
      }
      SettingsRow(tr("À partir de")) {
        InlineValue(model: model, key: "prod.from", value: prod["prod.from"] ?? "", placeholder: "10:00", width: 120, mono: true,
                    accept: { $0.range(of: #"^([01]?\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) != nil }) { prod["prod.from"] = $0 }
      }
      SettingsRow(tr("Vérifier toutes les")) {
        ChoiceValue(value: (prod["prod.every"] ?? "10") + " min", choices: Self.every.map { ($0, "\($0) min") }) { prod["prod.every"] = $0 }
      }
      SettingsRow(tr("Jours")) {
        HStack(spacing: 4) {
          ForEach(Self.days, id: \.0) { d, letter in
            let on = activeDays.contains(d)
            Button { toggle(d) } label: {
              Text(letter).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 24)
                .foregroundStyle(on ? Ink.onAccent : Ink.muted)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Ink.blue : Ink.fill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    .disabled(!loaded)
    .opacity(loaded ? 1 : 0.5)
  }

  var remembered: some View {
    SettingsSection("Ce que tes agents retiennent", count: memories.count,
                    note: tr("Les autorisations passent sans te le demander, les consignes ouvrent chaque nouvel agent. Jamais autorisés, quoi que tu répondes : push en force ou vers main, merge, suppressions, écritures Notion, Slack ou mail.")) {
      if memories.isEmpty {
        SettingsRow(tr("Rien pour l’instant"), detail: tr("« Toujours autoriser » sur une demande, ou « Retenir ? » quand tu donnes une règle à un agent, les garde ici.")) { EmptyView() }
      }
      ForEach(memories) { m in
        SettingsRow(m.text, detail: Self.applies(m), mono: m.kind == "permission") {
          GhostButton(title: tr("Oublier"), key: "") { forget(m.id) }
        }
      }
    }
  }

  // The sites beyond the local stack: a session the user logged into themselves, the autonomy they gave, by host.
  var browser: some View {
    SettingsSection("Navigateur de test", count: sites.count,
                    note: tr("Le navigateur de test de tes agents : leur Chrome sans fenêtre, jamais ton profil. Une session : tu t’es connecté toi-même dans une fenêtre à part, chaque agent la reprend jusqu’à ce que le site l’expire. Autonome : tes agents y cliquent et y saisissent sans te le demander, sur ce site exact. Envoi de fichier et code brut te sont toujours demandés.")) {
      if sites.isEmpty {
        SettingsRow(tr("Aucun site pour l’instant"), detail: tr("« Me connecter » ou « Toujours autoriser » sur la carte d’un agent les garde ici.")) { EmptyView() }
      }
      ForEach(sites) { s in
        SettingsRow(s.host, detail: Self.siteDetail(s), mono: true) {
          HStack(spacing: 8) {
            if s.session_at != nil { GhostButton(title: tr("Oublier la session"), key: "") { site { try await model.engine.forgetSession(s.host) } } }
            if s.autonomous { GhostButton(title: tr("Retirer l’autonomie"), key: "") { site { try await model.engine.revokeAutonomy(s.host) } } }
          }
        }
      }
    }
  }

  // Per Notion database, the status each stage moves a ticket to: its name, then its three roles, each a menu of that
  // database's statuses ("Aucun": that stage moves nothing).
  var statuses: some View {
    VStack(alignment: .leading, spacing: 30) {
      if bases.isEmpty {
        SettingsSection("Statuts Notion", note: Self.statusNote) {
          if let e = basesError {
            SettingsRow(tr("Statuts illisibles"), detail: e) { EmptyView() }
          } else {
            SettingsRow(tr("Aucune base pour l’instant"), detail: tr("Tes bases suivies et celles de tes tickets apparaissent ici dès que le moteur a lu leurs statuts.")) { EmptyView() }
          }
        }
      }
      ForEach(Array(bases.enumerated()), id: \.element.id) { n, base in
        SettingsSection(tr("Statuts · %@", base.title), note: n == bases.count - 1 ? Self.statusNote : nil) {
          ForEach(NotionStatuses.Role.allCases, id: \.self) { role in
            SettingsRow(role.label, detail: base.detail(role)) {
              ChoiceValue(value: base.value(role), choices: base.choices) { setRole(base.id, role, $0) }
            }
          }
        }
      }
    }
    .id("Statuts Notion")
    // Read each time the page opens: a load while the engine restarted left it empty until Crew relaunched.
    .task {
      for attempt in 0..<5 {
        do { bases = try await model.engine.notionStatuses(); basesError = nil; return }
        catch { basesError = error.localizedDescription; try? await Task.sleep(for: .seconds(Double(attempt + 1))) }
      }
    }
  }

  static var statusNote: String {
    tr("Crew ne recule jamais un statut et n’écrit rien d’autre dans Notion. Le fix que tu lances passe le ticket en cours directement ; la revue et le prochain déploiement arrivent en cartes, appliquées par toi.")
  }

  func setRole(_ base: String, _ role: NotionStatuses.Role, _ value: String) {
    Task {
      do { try await model.engine.setNotionRole(base, role, value); bases = try await model.engine.notionStatuses(); error = nil }
      catch { self.error = error.localizedDescription }
    }
  }

  // Per use of the engine, its model and its effort, each a menu (the default one said so: picking it puts it back).
  var models: some View {
    SettingsSection("Modèle et effort", note: AgentModels.note) {
      if uses.isEmpty {
        SettingsRow(tr("Moteur injoignable"), detail: tr("Les modèles de tes agents apparaissent ici dès que le moteur répond.")) { EmptyView() }
      }
      ForEach(uses) { u in
        SettingsRow(u.label, detail: u.detail) {
          HStack(spacing: 8) {
            ChoiceValue(value: u.value(.model), choices: u.choices(.model)) { setModel(u.use, .model, $0) }
            // One width for every effort, the widest's: the model menus line up in a column.
            ChoiceValue(value: u.value(.effort), choices: u.choices(.effort)) { setModel(u.use, .effort, $0) }
              .frame(width: 96, alignment: .trailing)
          }
        }
      }
    }
  }

  func setModel(_ use: String, _ field: AgentModels.Field, _ value: String) {
    Task {
      do { try await model.engine.setModel(use, field, value); uses = try await model.engine.models(); error = nil }
      catch { self.error = error.localizedDescription }
    }
  }

  // "Connecté · 2 h · Autonome, tous tes agents".
  static func siteDetail(_ s: EngineClient.Site) -> String {
    var parts: [String] = []
    if let at = s.session_at { parts.append(tr("Connecté") + (Clock.parse(at).map { " · " + Clock.ago($0) } ?? "")) }
    if s.autonomous { parts.append(tr("Autonome, tous tes agents")) }
    return parts.joined(separator: " · ")
  }

  func site(_ change: @escaping () async throws -> Void) {
    Task {
      do { try await change(); sites = try await model.engine.sites() } catch { self.error = error.localizedDescription }
    }
  }

  // What a memory is, what it applies to, and how much it served.
  static func applies(_ m: EngineClient.Memory) -> String {
    let what = m.kind == "permission" ? tr("Autorisation · tous tes agents, sans te le demander") : tr("Consigne · %@", ProposedAction.scopeLabel(m.scope).lowercased())
    let used = m.uses == 0 ? tr("pas encore servie")
      : Clock.parse(m.used_at).map { tr("a servi %d fois, la dernière %@", m.uses, Clock.ago($0)) } ?? tr("a servi %d fois", m.uses)
    return what + " · " + used
  }

  func forget(_ id: Int) {
    Task {
      do { try await model.engine.forget(id); memories = try await model.engine.memories() } catch { self.error = error.localizedDescription }
    }
  }

  var activeDays: Set<Int> { Set((prod["prod.days"] ?? "").split(separator: ",").compactMap { Int($0) }) }

  func toggle(_ d: Int) {
    var days = activeDays
    if days.contains(d) { days.remove(d) } else { days.insert(d) }
    prod["prod.days"] = days.sorted().map(String.init).joined(separator: ",")
  }
}

// A section of the page: its label in the side column's style, its rows ruled by hairlines, a note under them.
struct SettingsSection<Content: View>: View {
  var title: String
  var count: Int?
  var note: String?
  @ViewBuilder var content: Content
  @Environment(\.settingsPageTitle) private var pageTitle
  init(_ title: String, count: Int? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.count = count
    self.note = note
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if title != pageTitle || (count ?? 0) > 0 {
        HStack(spacing: 6) {
          if title != pageTitle { Text(tr(title)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.muted) }
          if let count, count > 0 { Text(verbatim: "\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.faint) }
        }
        .padding(.bottom, 6)
      }
      VStack(spacing: 0) { content }
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
      if let note {
        Text(note).font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineSpacing(1.5)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
      }
    }
    .id(title)
  }
}

// A row: its name (an app's mark before it, a line under it) on the left, its value or control on the right.
struct SettingsRow<Value: View>: View {
  var label: String
  var detail: String?
  var mark: String?
  var mono = false
  @ViewBuilder var value: Value
  init(_ label: String, detail: String? = nil, mark: String? = nil, mono: Bool = false, @ViewBuilder value: () -> Value) {
    self.label = label
    self.detail = detail
    self.mark = mark
    self.mono = mono
    self.value = value()
  }
  var body: some View {
    HStack(spacing: 16) {
      HStack(spacing: 9) {
        if let mark { Image(nsImage: BrandMark.image(mark, size: 15)).foregroundStyle(Ink.text) }
        VStack(alignment: .leading, spacing: 3) {
          Text(label).font(mono ? .mono(12) : .system(size: 13, weight: .medium)).foregroundStyle(Ink.bright)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          if let detail {
            Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .layoutPriority(1)
      Spacer(minLength: 16)
      value
    }
    .padding(.vertical, 10).frame(minHeight: 48)
    .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
  }
}

// A value edited in place: a click turns it into its field, ↵ keeps it, Esc puts it back (the key monitor), a click
// elsewhere keeps it. Empty, it shows its default, faint. Its keys are in the footer while it is edited.
struct InlineValue: View {
  @Bindable var model: IDEModel
  var key: String
  var value: String
  var placeholder: String
  var width: CGFloat = 320
  var mono = false
  var accept: (String) -> Bool = { _ in true }
  var save: (String) -> Void
  @State private var draft = ""
  @State private var hover = false
  @FocusState private var focused: Bool

  var editing: Bool { model.settingsEdit == key }
  var body: some View {
    let ok = accept(draft.trimmingCharacters(in: .whitespaces)) || draft.trimmingCharacters(in: .whitespaces).isEmpty
    HStack(spacing: 6) {
      if editing {
        TextField("", text: $draft, prompt: Text(placeholder).foregroundColor(Ink.faint))
          .textFieldStyle(.plain)
          .multilineTextAlignment(.trailing) // the text stays where it was shown
          .focused($focused)
          .onSubmit { commit() }
          .onAppear { draft = value; DispatchQueue.main.async { focused = true } }
          .onChange(of: focused) { _, on in if !on, editing { commit() } }
      } else {
        Spacer(minLength: 0)
        Text(value.isEmpty ? placeholder : value)
          .foregroundStyle(value.isEmpty ? Ink.faint : Ink.text)
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .font(mono ? .mono(12) : .system(size: 12.5))
    .padding(.horizontal, 8).frame(height: 28)
    .frame(maxWidth: width, alignment: .trailing)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(editing ? Ink.fill : hover ? Ink.fill : .clear))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(editing ? (ok ? Ink.selStroke : Ink.red) : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { if !editing { model.settingsEdit = key } }
    // Another value taken in hand: this one is kept first.
    .onChange(of: model.settingsEdit) { old, new in if old == key, let new, new != key { keep() } }
    .help(editing ? tr("↵ enregistre, Esc annule") : tr("Modifier"))
    .padding(.trailing, -8) // the text on the rows' right edge, the hover spilling into the margin
  }

  func commit() {
    guard editing else { return }
    if keep() { model.settingsEdit = nil }
  }

  @discardableResult func keep() -> Bool {
    let v = draft.trimmingCharacters(in: .whitespaces)
    guard v.isEmpty || accept(v) else { NSSound.beep(); return false }
    if v != value { save(v) }
    return true
  }
}

// A value picked from a short list: the same look as an edited value, a click lists the choices.
struct ChoiceValue: View {
  var value: String
  var choices: [(String, String)] // stored, shown
  var pick: (String) -> Void
  @State private var hover = false
  var body: some View {
    Menu {
      ForEach(choices, id: \.0) { c in Button(c.1) { pick(c.0) } }
    } label: {
      HStack(spacing: 5) {
        Text(value).font(.system(size: 12.5)).foregroundStyle(Ink.text)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.faint)
      }
      .padding(.horizontal, 8).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Ink.fill : .clear))
      .contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .onHover { hover = $0 }
    .padding(.trailing, -8)
  }
}

// The page's title, for its sections: one named as its page drops its label ("Navigateur de test" twice).
private struct SettingsPageTitle: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
  var settingsPageTitle: String {
    get { self[SettingsPageTitle.self] }
    set { self[SettingsPageTitle.self] = newValue }
  }
}
