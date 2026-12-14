// swift-tools-version: 5.10
import Foundation
import PackageDescription

let compiler =
  ProcessInfo.processInfo.environment["SWIFT_EXEC"]
  ?? "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
let host = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("lib/swift/host").path
let inc: [SwiftSetting] = [.unsafeFlags(["-I", host])]
let libs: [LinkerSetting] = [.unsafeFlags(["-L", host, "-Xlinker", "-rpath", "-Xlinker", host])]
let package = Package(
  name: "iOS-reloaded", platforms: [.macOS(.v14)],
  products: [.executable(name: "ios-reloaded", targets: ["CLI"])],
  targets: [
    .target(name: "Engine"),
    .target(name: "Transformer", swiftSettings: inc, linkerSettings: libs),
    .target(name: "Bridge"),
    .executableTarget(
      name: "CLI", dependencies: ["Engine", "Bridge", "Transformer"], swiftSettings: inc),
    .testTarget(name: "TransformerTests", dependencies: ["Transformer"], swiftSettings: inc),
    .testTarget(name: "BridgeTests", dependencies: ["Bridge"]),
    .testTarget(name: "EngineTests", dependencies: ["Engine"]),
    .testTarget(name: "CLITests", dependencies: ["CLI"], swiftSettings: inc),
  ])
