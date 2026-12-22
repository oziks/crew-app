import Foundation

// A transcript following its bottom: what one change of the scroll view's geometry means. The user scrolling up (the
// offset going up while nothing else moves) stops following; reaching the bottom again resumes it. While following,
// any growth (a streamed message getting longer, a tool's result, an image, a card opening or closing above the
// composer) scrolls back down to the true bottom at once, not only when a new message comes in.
public struct ScrollSpot: Equatable, Sendable {
  public var offset, content, container: CGFloat
  public init(offset: CGFloat, content: CGFloat, container: CGFloat) { (self.offset, self.content, self.container) = (offset, content, container) }
  public var gap: CGFloat { content - offset - container } // what is left below the fold
  public var atBottom: Bool { gap <= 60 }
}

public enum Follow {
  // follow: whether it keeps following; scroll: whether to scroll down now; older: the user scrolled up near the top.
  public static func next(_ old: ScrollSpot, _ new: ScrollSpot, following: Bool) -> (follow: Bool, scroll: Bool, older: Bool) {
    let still = new.content == old.content && new.container == old.container
    if still && new.offset < old.offset - 1 && !new.atBottom { return (false, false, new.offset < 400) }
    let follow = following || new.atBottom
    return (follow, follow && !still && new.gap > 0.5, false)
  }
}
