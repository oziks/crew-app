// swift-tools-version:6.0
import PackageDescription

// CrewCore holds the pure logic (feed decoding, log parsing, next step, search, the engine transcript); checks runs
// its tests (`./test.sh`: the Command Line Tools ship neither XCTest nor Swift Testing). CrewUI is what the panel and
// Crew share: the theme and the script runner.
let package = Package(
  name: "CrewPanel",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "CrewCore", path: "Sources/CrewCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "CrewUI", dependencies: ["CrewCore"], path: "Sources/CrewUI", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "CrewPanel", dependencies: ["CrewCore", "CrewUI"], path: "Sources/CrewPanel",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "CrewApp", dependencies: ["CrewCore", "CrewUI"], path: "Sources/CrewApp",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "checks", dependencies: ["CrewCore"], path: "Sources/checks",
                      swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
