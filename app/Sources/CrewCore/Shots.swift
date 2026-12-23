import Foundation

// A screenshot one of the ticket's agents took in its test browser, as the engine lists them (GET /topics/:id/shots,
// engine/shots.mjs): the file, the agent and the moment of its conversation, and a caption read back from its calls.
public struct Shot: Decodable, Identifiable, Equatable, Hashable, Sendable {
  public var agentId: Int
  public var kind: String
  public var label: String? // the agent's default name, as its tab says it
  public var seq: Int // the event that brought it: its conversation scrolls there
  public var index: Int // a call that saved several: which one
  public var at: String
  public var path: String
  public var url: String?
  public var page: String? // the URL's path and query
  public var step: String? // the browser call before it: "Clic sur « Effacer »"
  public var verify: String? // the verify card it was playing, by its name
  public var fullPage: Bool? // a whole-page screenshot: tall, read from the top
  public var element: String? // a screenshot of one element of the page
  public var prompt: String? // the message that started its turn, in one line (the opening context before any)
  public var promptSeq: Int? // that message's event: « Demandé : … » scrolls there

  public var id: String { "\(agentId)-\(seq)-\(index)" }

  public init(agentId: Int, kind: String = "chat", label: String? = nil, seq: Int, index: Int = 0, at: String, path: String,
              url: String? = nil, page: String? = nil, step: String? = nil, verify: String? = nil, fullPage: Bool? = nil, element: String? = nil,
              prompt: String? = nil, promptSeq: Int? = nil) {
    self.agentId = agentId; self.kind = kind; self.label = label; self.seq = seq; self.index = index; self.at = at; self.path = path
    self.url = url; self.page = page; self.step = step; self.verify = verify; self.fullPage = fullPage; self.element = element
    self.prompt = prompt; self.promptSeq = promptSeq
  }

  // Its title: the page it shows, else the file's name.
  public var title: String { page.flatMap { $0.isEmpty ? nil : $0 } ?? (path as NSString).lastPathComponent }
  // What led to it, in a line: the step, else what it captured.
  public var detail: String {
    if let element, !element.isEmpty { return tr("Capture de « %@ »", element) }
    if let step, !step.isEmpty { return step }
    return fullPage == true ? tr("Page entière") : tr("Capture")
  }
  // The host the page was on, when it is not the usual local stack: worth saying.
  public var host: String? { url.flatMap { URL(string: $0)?.host } }
  public var date: Date? { Clock.parse(at) }

  public static func decode(_ data: Data) throws -> [Shot] {
    struct R: Decodable { var shots: [Shot] }
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try d.decode(R.self, from: data).shots
  }
}

// The gallery's arithmetic, shared by the ticket page and the side column (and checked in checks).
public enum ShotGallery {
  // How many the side column shows before « Tout voir », and the page before its fold.
  public static let side = 3
  public static let page = 6

  // What one gallery shows: the ticket's page every agent's screenshots, an agent's side column (or its inline ones)
  // that agent's only, in the same order. nil: the whole ticket.
  public static func scoped(_ shots: [Shot], agent: Int?) -> [Shot] {
    guard let agent else { return shots }
    return shots.filter { $0.agentId == agent }
  }

  // Its neighbour in the list, for ← and →: stops at both ends (no wrap, as Quick Look).
  public static func step(_ shots: [Shot], from id: String, by delta: Int) -> String? {
    guard let i = shots.firstIndex(where: { $0.id == id }) else { return shots.first?.id }
    let j = min(max(i + delta, 0), shots.count - 1)
    return shots[j].id
  }

  // A shot's place for the viewer's counter: "3 / 9".
  public static func position(_ shots: [Shot], of id: String) -> String {
    guard let i = shots.firstIndex(where: { $0.id == id }) else { return "" }
    return "\(i + 1) / \(shots.count)"
  }

  // How a thumbnail frames a screenshot of size w × h in a tile of aspect `tile` (width / height): a page fills the
  // tile from its top-left (a page reads from there; a full page's top is what the agent looked at), a screenshot much
  // narrower than the tile that is not a full page (a phone viewport, an element) is fitted whole on the tile's ground.
  public enum Fit: Equatable, Sendable { case fillTop, fit }
  public static func fit(width w: Double, height h: Double, tile: Double, fullPage: Bool = false) -> Fit {
    guard w > 0, h > 0 else { return .fit }
    return !fullPage && w / h < tile * 0.6 ? .fit : .fillTop
  }

  // The pixel size to decode a thumbnail at (the longest side ImageIO caps): what the tile shows of it, at the display
  // scale, so a tall page filled from its top still has a crisp width. Rounded up to 128 px steps, so close tile sizes
  // share a decode; never past the file's own size.
  public static func decodeSize(width w: Double, height h: Double, tileWidth: Double, tile: Double, fit: Fit, scale: Double) -> Int {
    guard w > 0, h > 0, tile > 0 else { return Int(tileWidth * scale) }
    let tileHeight = tileWidth / tile
    let k = fit == .fillTop ? max(tileWidth / w, tileHeight / h) : min(tileWidth / w, tileHeight / h)
    let needed = max(w, h) * k * scale
    return min(Int((needed / 128).rounded(.up) * 128), Int(max(w, h)))
  }
}
