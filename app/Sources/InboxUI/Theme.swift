import AppKit
import InboxCore
import SwiftUI

// Direction A from the palette research: Radix slate neutrals (tinted toward the accent), blue #316bff as the
// one accent, Radix state colors (step 11 for text, lighter in dark). Both themes follow the system.
public extension NSColor {
  convenience init(hex: UInt32, _ alpha: Double = 1) {
    self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
              blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
  }
}

public extension Color {
  init(hex: UInt32, _ alpha: Double = 1) { self.init(nsColor: NSColor(hex: hex, alpha)) }

  public static func dyn(_ dark: UInt32, _ light: UInt32, _ alpha: Double = 1, lightAlpha: Double? = nil) -> Color {
    Color(nsColor: NSColor(name: nil) { ap in
      ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark, alpha) : NSColor(hex: light, lightAlpha ?? alpha)
    })
  }
}

public enum Ink {
  // Slate 1/2 for the detail and list column, slate 3 for raised surfaces; text tiers are slate 12/11/10.
  public static let bg = Color.dyn(0x151618, 0xffffff)
  public static let side = Color.dyn(0x111113, 0xf7f7f8) // the list column and the inspector
  public static let well = Color.dyn(0x0b0c0e, 0xe9ebef) // Inbox IDE 2: the window's ground, under the content card
  public static let strip = Color.dyn(0x0e0e10, 0xeeeef1) // the tab strip: a step below the content, so the active tab reads as part of it
  // The strip's line and the active tab's outline, which runs on from it: opaque, so it reads the same over the strip
  // and over the tab (the 8 % line came out darker on the strip than on the tab). It is the 8 % line laid on the strip.
  public static let tabLine = Color.dyn(0x212123, 0xdbdbde)
  public static let text = Color.dyn(0xd4d6da, 0x2e3238) // prose and rows: a step under bright, so bold and titles stand out
  public static let bright = Color.dyn(0xedeef0, 0x1c2024)
  public static let soft = Color.dyn(0xa0a4ab, 0x5f636b) // same as muted (kept for old call sites)
  public static let muted = Color.dyn(0xa0a4ab, 0x5f636b)
  public static let faint = Color.dyn(0x80848c, 0x6e727a) // metadata: still AA (4.5:1) on every surface
  // Hairlines and fills as alpha, white on dark and black on light, so they sit on any surface.
  public static let line = Color.dyn(0xffffff, 0x000000, 0.08, lightAlpha: 0.08)
  public static let fill = Color.dyn(0xffffff, 0x000000, 0.05, lightAlpha: 0.045)
  public static let fillStrong = Color.dyn(0xffffff, 0x000000, 0.09, lightAlpha: 0.07)
  public static let bar = Color.dyn(0x111113, 0xf7f7f8)
  public static let raised = Color.dyn(0x1c1d20, 0xffffff)
  public static let blue = Color.dyn(0x2b62ee, 0x2b62ee) // the accent blue, a shade deeper so white on it passes AA
  public static let blueLight = Color.dyn(0x86a8ff, 0x2457d6) // the same blue as text
  public static let amber = Color.dyn(0xf5c04a, 0x9a5b00)
  public static let amberDot = Color.dyn(0xffc53d, 0xf5a623) // a state dot: the solid amber, not the text one
  public static let red = Color.dyn(0xff8f8b, 0xc62a2f)
  public static let green = Color.dyn(0x4cc38a, 0x1e7a52)
  public static let cyan = Color.dyn(0x2ec4ac, 0x007a6a) // Radix teal: an agent at work
  public static let onAccent = Color.dyn(0xffffff, 0xffffff)
  // Radix violet, only for cards that improve Crew itself (a tool to build, a habit to keep): the user's call, 2026-12-17.
  public static let violet = Color.dyn(0xbaa7ff, 0x6550b9) // as text
  public static let violetSolid = Color.dyn(0x6e56cf, 0x6e56cf) // a button, a border, a dot
  // A card's kind, the user's code (2026-12-17): reminders in calendar red, Crew's own cards violet, permissions blue.
  public static let calendar = Color.dyn(0xff9592, 0xce2c31) // as text
  public static let calendarSolid = Color.dyn(0xe5484d, 0xe5484d)
  // Selected row: the accent's subtle background with its border; highlighted menu line: a lighter wash.
  public static let selTop = Color.dyn(0x1d2844, 0xeff3ff)
  public static let selBottom = Color.dyn(0x1d2844, 0xeff3ff)
  public static let selStroke = Color.dyn(0x233e82, 0xb7cbff)
  public static let highlight = Color.dyn(0x316bff, 0x316bff, 0.16, lightAlpha: 0.08)

  public static func tone(_ t: NextStep.Tone) -> Color {
    switch t {
    case .amber: return amber
    case .red: return red
    case .green: return green
    case .blue: return blueLight
    case .cyan: return cyan
    case .neutral: return soft
    }
  }

  // A tag keeps its color from one launch to the next.
  public static func tag(_ name: String) -> Color {
    let palette = [blueLight, green, amber, cyan]
    return palette[name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % palette.count]
  }

  public static func kind(_ k: String) -> (symbol: String, color: Color) {
    switch k {
    case "assigned": return ("person.badge.plus", green)
    case "mention": return ("at", blueLight)
    case "comment": return ("text.bubble", cyan)
    case "status": return ("arrow.triangle.2.circlepath", amber)
    case "new_ticket": return ("plus.square", soft)
    case "manual": return ("pencil", soft)
    case "agent": return ("terminal", cyan)
    case "notification": return ("bell", blueLight)
    default: return ("circle", soft)
    }
  }

  // Notion status dot: shipped green, in review blue, ongoing amber, the rest grey.
  public static func status(_ s: String) -> Color {
    let l = s.lowercased()
    if ["solved", "released", "success", "done", "deploy", "shipped"].contains(where: l.contains) { return green }
    if ["review", "qa", "test"].contains(where: l.contains) { return blueLight }
    if ["ongoing", "coding", "progress", "doing"].contains(where: l.contains) { return amber }
    return muted
  }
}

public extension Font {
  // The terminal's font (Ghostty's JetBrainsMono Nerd Font) when it is installed, else the system's mono.
  public static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    if let family = monoFamily { return .custom(family, size: size).weight(weight) }
    return .system(size: size, weight: weight, design: .monospaced)
  }

  static let monoFamily: String? = {
    let installed = Set(NSFontManager.shared.availableFontFamilies)
    return ["JetBrainsMono Nerd Font Mono", "JetBrainsMono Nerd Font", "JetBrains Mono"].first { installed.contains($0) }
  }()
}
