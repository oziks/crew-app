import InboxCore
import SwiftUI

// Small pieces the panel and the IDE share.

public struct Kbd: View {
  var key: String
  public init(_ key: String) { self.key = key }
  public var body: some View {
    Text(key).font(.mono(10.5, .medium)).foregroundStyle(Ink.soft)
      .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
      .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.fillStrong))
  }
}

public struct TagChip: View {
  var tag: String
  public init(tag: String) { self.tag = tag }
  public var body: some View {
    // Tags stay gray: color is kept for states.
    HStack(spacing: 5) {
      Text(tag).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted).lineLimit(1)
    }
    .padding(.horizontal, 6).frame(height: 18)
    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.fill))
  }
}

public struct LiveDot: View {
  var color: Color
  var live: Bool
  @State private var dim = false
  public init(color: Color, live: Bool) { self.color = color; self.live = live }
  public var body: some View {
    Circle().fill(color).frame(width: 6, height: 6)
      .opacity(live && dim ? 0.3 : 1)
      .onAppear {
        guard live else { return }
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
      }
  }
}
