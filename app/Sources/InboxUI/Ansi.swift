import InboxCore
import SwiftUI

// A command's output with its terminal colors, in the app's palette.
public extension Ansi {
  static func render(_ s: String) -> AttributedString {
    runs(s).reduce(into: AttributedString()) { out, r in
      var a = AttributedString(r.text)
      if let tone = r.tone {
        a.foregroundColor = switch tone {
        case .faint: Ink.faint
        case .red: Ink.red
        case .green: Ink.green
        case .amber: Ink.amber
        case .blue: Ink.blueLight
        case .cyan: Ink.cyan
        case .bright: Ink.bright
        }
      } else if r.dim {
        a.foregroundColor = Ink.faint
      }
      if r.bold { a.inlinePresentationIntent = .stronglyEmphasized }
      out += a
    }
  }
}
