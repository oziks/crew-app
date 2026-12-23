import Foundation

// Runs ticket-action.sh and other commands with the login shell's PATH (an app started by launchd has a bare one).
public actor Runner {
  public init() {}
  public struct Result: Sendable { public var status: Int32; public var stdout: String }

  private var env: [String: String]?
  private let repo: String = Bundle.main.object(forInfoDictionaryKey: "CrewRepo") as? String
    ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../..").standardized.path // unbundled: its own checkout

  public func script(_ args: [String]) async -> Result {
    await exec(repo + "/ticket-action.sh", args)
  }

  public func command(_ name: String, _ args: [String]) async -> Result {
    await exec("/usr/bin/env", [name] + args)
  }

  private func exec(_ path: String, _ args: [String]) async -> Result {
    let env = environment()
    return await withCheckedContinuation { cont in
      // Read stdout while the command runs: the feed outgrows the pipe buffer (64 KB), and a script blocked on a
      // full pipe never exits.
      DispatchQueue.global(qos: .userInitiated).async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return cont.resume(returning: Result(status: -1, stdout: "")) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        cont.resume(returning: Result(status: p.terminationStatus, stdout: String(decoding: data, as: UTF8.self)))
      }
    }
  }

  private func environment() -> [String: String] {
    if let env { return env }
    var e = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let fallback = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lic", "printf '<<%s>>' \"$PATH\""]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    var path = fallback
    if (try? p.run()) != nil {
      let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      p.waitUntilExit()
      if let r = s.range(of: "<<"), let end = s.range(of: ">>", range: r.upperBound..<s.endIndex) {
        let found = String(s[r.upperBound..<end.lowerBound])
        if !found.isEmpty { path = found }
      }
    }
    e["PATH"] = path
    e["REX_BLOCK"] = ""
    e["REX_SESSION"] = e["REX_SESSION"] ?? "claude"
    env = e
    return e
  }
}
