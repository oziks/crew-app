// swift-tools-version:6.0
import PackageDescription

// InboxCore holds the pure logic (feed decoding, log parsing, next step, search, the engine transcript); checks runs
// its tests (`./test.sh`: the Command Line Tools ship neither XCTest nor Swift Testing). InboxUI is what the panel and
// the IDE share: the theme and the script runner.
let package = Package(
  name: "InboxPanel",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "InboxCore", path: "Sources/InboxCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "InboxUI", dependencies: ["InboxCore"], path: "Sources/InboxUI", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "InboxPanel", dependencies: ["InboxCore", "InboxUI"], path: "Sources/InboxPanel",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "InboxIDE", dependencies: ["InboxCore", "InboxUI"], path: "Sources/InboxIDE",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "checks", dependencies: ["InboxCore"], path: "Sources/checks",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
