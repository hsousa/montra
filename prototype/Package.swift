// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "proto", platforms: [.macOS("27.0")],
  targets: [.executableTarget(name: "proto", swiftSettings: [.swiftLanguageMode(.v5)])])
