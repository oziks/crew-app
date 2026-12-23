import Foundation

// What can be done on a ticket, one list for the ⌥Space panel and the IDE: same labels, keys, groups and conditions,
// so the two never diverge. Each app only says how it performs an operation (the panel hands agents to the IDE, the IDE
// runs them in place).
public struct TicketAction: Identifiable, Equatable {
  public enum Op: Equatable {
    case next(NextStep.Action) // the suggested step (↵)
    case fix, newFix, analyse, chat
    case openIDE // the panel only: the IDE is where the ticket opens
    case openAgent(Int)
    case status(String) // a ticket-action.sh state: triaged, doing, done, ignored, seen
    case notion, seenAll
    case remind, unremind // a reminder on the ticket (Plus tard), or none
    case wait // waiting on someone: a reminder of kind wait, its follow-up date
  }

  public var group: String
  public var label: String
  public var key: String // "⌘D", "⇧⌘F", "↵", "" for none
  public var symbol: String // SF Symbol
  public var danger = false
  public var op: Op
  public var id: String { group + "|" + label }

  // The toast once done, for a status change.
  public var done: String {
    switch op {
    case .status("done"): return tr("→ Terminé")
    case .status("ignored"): return tr("→ Ignoré")
    case .status("doing"): return tr("→ En cours")
    case .status("seen"): return tr("marqué lu")
    case .status("triaged"): return label == tr("Rouvrir (à faire)") ? tr("rouvert → À faire") : tr("→ À faire")
    default: return label
    }
  }
}

public enum TicketActions {
  // inIDE drops what only makes sense from the panel (opening the IDE).
  public static func of(_ t: Topic, inIDE: Bool = false) -> [TicketAction] {
    let n = NextStep.of(t)
    var a = [TicketAction(group: "Suggéré", label: n.button, key: "↵", symbol: "return", op: .next(n.action))]
    if !t.closed, !t.isPilot { // a pilot is talked to in its page: no ticket agent on it
      a.append(TicketAction(group: "Agents", label: tr("Corriger"), key: "⌘F", symbol: "hammer", op: .fix))
      if t.agents.contains(where: { $0.kind == "fix" }) {
        a.append(TicketAction(group: "Agents", label: tr("Nouvel agent fix"), key: "⇧⌘F", symbol: "plus", op: .newFix))
      }
      a.append(TicketAction(group: "Agents", label: tr("Analyser (lecture seule)"), key: "⇧⌘A", symbol: "magnifyingglass", op: .analyse))
      a.append(TicketAction(group: "Agents", label: tr("Discussion sur le ticket"), key: "⇧⌘N", symbol: "bubble.left", op: .chat))
      if !inIDE {
        a.append(TicketAction(group: "Agents", label: tr("Ouvrir dans l’IDE"), key: "⌘I", symbol: "macwindow", op: .openIDE))
      }
      for ag in t.agents.prefix(3) {
        a.append(TicketAction(group: "Agents", label: tr("Ouvrir « %@ »", ag.name), key: "", symbol: "bubble.left.and.text.bubble.right", op: .openAgent(ag.id)))
      }
    }
    if t.state == "doing" {
      a.append(TicketAction(group: "Statut", label: tr("Remettre à faire"), key: "⌘T", symbol: "arrow.uturn.backward", op: .status("triaged")))
    } else if t.closed {
      a.append(TicketAction(group: "Statut", label: tr("Rouvrir (à faire)"), key: "⌘T", symbol: "arrow.uturn.backward", op: .status("triaged")))
    } else {
      a.append(TicketAction(group: "Statut", label: tr("Passer en cours"), key: "⌘E", symbol: "play", op: .status("doing")))
    }
    if !t.closed {
      a.append(TicketAction(group: "Statut", label: tr("Terminé"), key: "⌘D", symbol: "checkmark.circle", op: .status("done")))
      a.append(TicketAction(group: "Statut", label: tr("Ignorer le ticket"), key: "⌘⌫", symbol: "xmark.circle", danger: true, op: .status("ignored")))
      // After the status changes: the header shows the first two, and closing comes before setting aside.
      a.append(TicketAction(group: "Statut", label: t.snoozed ? tr("Changer le rappel…") : tr("Me le rappeler…"), key: "⇧⌘L", symbol: "clock", op: .remind))
      a.append(TicketAction(group: "Statut", label: t.reminder?.kind == "wait" ? tr("Changer l’attente…") : tr("En attente de quelqu’un…"), key: "⇧⌘E", symbol: "person.badge.clock", op: .wait))
      if t.reminder != nil { a.append(TicketAction(group: "Statut", label: tr("Retirer le rappel"), key: "", symbol: "clock.badge.xmark", op: .unremind)) }
    }
    if !t.isPilot { a.append(TicketAction(group: "Notion", label: tr("Ouvrir dans Notion"), key: "⌘O", symbol: "arrow.up.right.square", op: .notion)) }
    if t.unread {
      a.append(TicketAction(group: "Notion", label: tr("Marquer lu"), key: "⌘R", symbol: "envelope.open", op: .status("seen")))
    }
    a.append(TicketAction(group: "Notion", label: tr("Tout marquer lu"), key: "⇧⌘R", symbol: "tray", op: .seenAll))
    return a
  }
}
