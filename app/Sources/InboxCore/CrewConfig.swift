import Foundation

// Crew's settings file, ~/.notion-inbox/config.json (CREW_CONFIG points elsewhere): the one config.mjs reads for the
// engine. The app only takes what it shows: the repository's name and the two links' defaults.
public enum CrewConfig {
  public static var path: String {
    ProcessInfo.processInfo.environment["CREW_CONFIG"] ?? NSHomeDirectory() + "/.notion-inbox/config.json"
  }

  nonisolated(unsafe) static var values: [String: Any] = load()

  static func load() -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: path),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return json
  }

  // The file read again: a change another of the apps made (the panel follows the IDE's language).
  public static func reload() { values = load() }

  // Sets a top-level key and writes the file back, keeping its other keys (the settings page's language choices).
  public static func set(_ key: String, _ value: String) {
    var json = load()
    json[key] = value
    guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: data + Data("\n".utf8), attributes: [.posixPermissions: 0o600])
    values = json
  }

  // A value by its dotted key ("links.github"), nil when absent or empty.
  public static func string(_ key: String) -> String? {
    var node: Any? = values
    for part in key.split(separator: ".") { node = (node as? [String: Any])?[String(part)] }
    guard let s = (node as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
    return s
  }

  // The user's first name, as Crew's messages call them (CREW_USER_NAME, else "name"), « l'utilisateur » when unset.
  // capital: at the start of a sentence.
  public static func userName(capital: Bool = false) -> String {
    let env = ProcessInfo.processInfo.environment["CREW_USER_NAME"]?.trimmingCharacters(in: .whitespaces)
    let name = env.flatMap { $0.isEmpty ? nil : $0 } ?? string("name") ?? "l’utilisateur"
    return capital ? name.prefix(1).uppercased() + name.dropFirst() : name
  }

  // The repository agents work in, by its folder's name ("my-app" for ~/Projects/my-app).
  public static var repoName: String? { string("repo").map { URL(fileURLWithPath: $0).lastPathComponent } }
}
