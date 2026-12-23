import AppKit
import InboxCore

// The look of every Inbox app (panel, IDE, IDE 2), set in the IDE's settings: the system's, light or dark. Kept in a
// defaults domain they share; a change is broadcast so the running ones follow at once.
public enum Appearance: String, CaseIterable, Sendable {
  case system, light, dark

  static let defaults = UserDefaults(suiteName: "local.notion-inbox.shared")
  static let changed = Notification.Name("local.notion-inbox.appearance")

  public var label: String { switch self { case .system: tr("Système"); case .light: tr("Clair"); case .dark: tr("Sombre") } }

  public static var current: Appearance { defaults?.string(forKey: "appearance").flatMap(Appearance.init) ?? .system }

  @MainActor public static func set(_ a: Appearance) {
    defaults?.set(a.rawValue, forKey: "appearance")
    apply()
    DistributedNotificationCenter.default().postNotificationName(changed, object: nil, deliverImmediately: true)
  }

  @MainActor public static func apply() {
    switch current {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }

  // At launch: the look set, and the next ones another app sets. --light / --dark (screenshots) win over it.
  @MainActor public static func follow() {
    let args = CommandLine.arguments
    guard !args.contains("--light"), !args.contains("--dark") else { return }
    apply()
    DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { apply() }
    }
  }
}
