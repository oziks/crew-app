import Foundation

// Crew's menu bar item: the crow alone, a dot beside it while at least one agent waits on the user (a request, a card,
// a failure), a "!" while the engine is down.
public enum MenuBarMark: Equatable, Sendable {
  case calm, waiting, down
}

public enum MenuBarState {
  public static func mark(waiting: Int, connected: Bool) -> MenuBarMark {
    !connected ? .down : waiting > 0 ? .waiting : .calm
  }

  // The tooltip: "Crew · 3 t’attendent · 5 travaillent"; the engine down says so first.
  public static func tooltip(waiting: Int, working: Int, connected: Bool) -> String {
    var parts = ["Crew"]
    if !connected { parts.append(tr("moteur arrêté")) }
    if waiting > 0 { parts.append(waiting == 1 ? tr("1 t’attend") : tr("%d t’attendent", waiting)) }
    if working > 0 { parts.append(working == 1 ? tr("1 travaille") : tr("%d travaillent", working)) }
    if parts.count == 1 { parts.append(tr("rien en cours")) }
    return parts.joined(separator: " · ")
  }

  // Crew sits in the Dock only while one of its windows shows: its window closed, it lives on in the menu bar alone.
  public static func inDock(visibleWindows: Int) -> Bool { visibleWindows > 0 }
}
