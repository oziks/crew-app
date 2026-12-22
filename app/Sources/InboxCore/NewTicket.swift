import Foundation

// "Nouveau ticket" (⌘N): a title makes one ticket now, in a watched Notion database; a longer text (a Slack thread,
// meeting notes) goes to an agent that drafts the tickets and creates them only after the user's go.
public struct NotionBase: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public init(id: String, title: String) { self.id = id; self.title = title }
}

public enum NewTicket {
  // A title is one line of a title's length; anything else is a text to cut into tickets.
  public static func isDraft(_ text: String) -> Bool {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.contains("\n") || t.count > 140
  }

  // The base to propose: the one used last if still watched, else the first.
  public static func base(_ bases: [NotionBase], last: String?) -> String? {
    bases.first { $0.id == last }?.id ?? bases.first?.id
  }
}

public struct CreatedTicket: Decodable, Equatable, Sendable {
  public var topicId: Int
  public var title: String
  public var existed: Bool
  public init(topicId: Int, title: String, existed: Bool) { self.topicId = topicId; self.title = title; self.existed = existed }
}
