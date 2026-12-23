import Foundation
import InboxCore
import Observation
import SwiftUI

// The app's language (L10n.language), observable: a root view keyed on `code` (`.id`) is drawn again in it at once.
// Set in the IDE's settings, written to the config, and broadcast so the panel, another process, follows too.
@MainActor @Observable public final class AppLanguage {
  public static let shared = AppLanguage()
  public private(set) var code = L10n.language
  static let changed = Notification.Name("local.notion-inbox.language")

  private init() {
    DistributedNotificationCenter.default().addObserver(forName: Self.changed, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { AppLanguage.shared.reload() }
    }
  }

  public func set(_ language: String) {
    guard L10n.languages.contains(language) else { return }
    CrewConfig.set("language", language)
    L10n.language = language
    code = language
    DistributedNotificationCenter.default().postNotificationName(Self.changed, object: nil, deliverImmediately: true)
  }

  // The config read again: the language another app set.
  public func reload() {
    L10n.reload()
    if code != L10n.language { code = L10n.language }
  }
}

// A window's root drawn again in the new language: the content's identity follows the language, this wrapper's does
// not, so what is attached to it (onAppear, a model's boot) runs once.
public struct LanguageKeyed<Content: View>: View {
  let content: Content
  public init(@ViewBuilder _ content: () -> Content) { self.content = content() }
  public var body: some View { content.id(AppLanguage.shared.code) }
}
