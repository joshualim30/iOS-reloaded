import Darwin
import Foundation
import Transformer

/// Decide whether the selected toolchain can hot reload by exercising it, not by
/// matching version strings. The probe runs the same steps a real session does on
/// a tiny sample: generate a patch with the transformer, compile the host with the
/// hot flags and the patch against it for the iOS Simulator, sign and verify the
/// patch, then compile, sign and load the same patch into a macOS host process and
/// check that the replacement runs. Only successful probes are cached.
struct ToolchainProbe: Codable, Equatable {
  /// Bump when the probe's steps change so older cached results are ignored.
  static let version = 2

  let key: String
  let passed: Bool
  /// The step that failed, if any: transform, simulator, signing, host or load.
  let stage: String?
  let diagnostics: String?
  let date: Date

  static var cacheDirectory: URL { machine.appendingPathComponent("toolchains") }

  /// Identify the toolchain by Xcode's build version and the full compiler banner.
  static func key(xcode: String, swift: String) -> String {
    let lines = xcode.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    let build = lines.first { $0.hasPrefix("Build version") } ?? lines.first ?? xcode
    return digest("probe-v\(version)\n\(build)\n\(swift)")
  }

  /// A nil cache runs an isolated check, even if another checkout has a result.
  static func result(
    xcode: String, swift: String, refresh: Bool = false, cache: URL? = cacheDirectory,
    evaluate: (String) -> Self = execute
  ) throws -> Self {
    let key = key(xcode: xcode, swift: swift)
    guard let cache else { return evaluate(key) }
    try privateDir(cache)
    let file = cache.appendingPathComponent(key + ".json")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if !refresh, let attrs = try? fm.attributesOfItem(atPath: file.path),
      attrs[.type] as? FileAttributeType == .typeRegular,
      attrs[.ownerAccountID] as? Int == Int(getuid()),
      (attrs[.posixPermissions] as? Int ?? 0o777) & 0o022 == 0,
      let data = try? Data(contentsOf: file),
      let saved = try? decoder.decode(Self.self, from: data), saved.key == key, saved.passed
    {
      return saved
    }
    // A failed CLI refresh must retire the stale pass, but never persist a
    // transient failure that would block future sessions in other checkouts.
    if refresh, unlink(file.path) != 0, errno != ENOENT {
      throw Problem("Cannot invalidate the previous toolchain check.")
    }
    let outcome = evaluate(key)
    guard outcome.passed else { return outcome }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(outcome).write(to: file, options: .atomic)
    return outcome
  }

  // MARK: - The probe

  private static let module = "IOSReloadedProbe"
  private static let filename = "Sample.swift"
  private static let before = """
    struct Sample {
      var value: Int { 1 }
    }

    """
  private static let after = before.replacingOccurrences(of: "{ 1 }", with: "{ 2 }")
  // Spelled in two parts: SwiftPM scans executable targets for the attribute
  // and would otherwise compile this CLI as a library.
  private static let runner =
    "import Darwin\n\n@" + """
      main enum Runner {
        static func main() {
          let first = Sample().value
          guard dlopen(CommandLine.arguments[1], RTLD_NOW) != nil else {
            print(String(cString: dlerror()))
            exit(2)
          }
          print("\\(first) \\(Sample().value)")
        }
      }

      """

  struct Failure: Error {
    let stage: String
    let message: String
  }

  static func execute(key: String) -> Self {
    do {
      try perform()
      return Self(key: key, passed: true, stage: nil, diagnostics: nil, date: Date())
    } catch let failure as Failure {
      return Self(
        key: key, passed: false, stage: failure.stage,
        diagnostics: diagnosticSummary(failure.message), date: Date())
    } catch {
      return Self(
        key: key, passed: false, stage: "setup", diagnostics: error.localizedDescription,
        date: Date())
    }
  }

  private static func perform() throws {
    let work = fm.temporaryDirectory.appendingPathComponent(
      "ios-reloaded-probe-" + UUID().uuidString)
    try privateDir(work)
    defer { try? fm.removeItem(at: work) }
    try before.write(to: work.appendingPathComponent(filename), atomically: true, encoding: .utf8)
    try runner.write(
      to: work.appendingPathComponent("Runner.swift"), atomically: true, encoding: .utf8)
    let patch: String
    do {
      patch = try Transformer.patch(
        before: before, after: after, module: module, filename: filename)
    } catch {
      throw Failure(stage: "transform", message: "\(error)")
    }
    try patch.write(
      to: work.appendingPathComponent("Patch.swift"), atomically: true, encoding: .utf8)

    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "x86_64"
    #endif
    let hot = [
      "-Onone", "-Xfrontend", "-enable-implicit-dynamic", "-Xfrontend", "-enable-private-imports",
    ]
    let patchFlags = [
      "-emit-library", "-parse-as-library", "-Onone", "-enable-private-imports",
      "-Xlinker", "-undefined", "-Xlinker", "dynamic_lookup",
    ]

    // 1. The iOS Simulator build a session performs: hot host module, then the patch.
    let simDir = work.appendingPathComponent("simulator")
    try privateDir(simDir)
    let simSDK = try step(
      "simulator", ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"],
      stdoutOnly: true)
    let simTarget = "\(arch)-apple-ios17.0-simulator"
    let simCommon = [
      "-target", simTarget, "-sdk", simSDK,
      "-module-cache-path", simDir.appendingPathComponent("cache").path,
    ]
    try step(
      "simulator",
      ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "swiftc"] + simCommon + hot + [
        "-parse-as-library", "-module-name", module, "-emit-library", "-emit-module",
        "-emit-module-path", simDir.appendingPathComponent(module + ".swiftmodule").path,
        work.appendingPathComponent(filename).path,
        "-o", simDir.appendingPathComponent("lib\(module).dylib").path,
      ])
    let simPatch = simDir.appendingPathComponent("Patch.dylib")
    try step(
      "simulator",
      ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "swiftc"] + simCommon + patchFlags + [
        "-module-name", "Patch", "-I", simDir.path,
        work.appendingPathComponent("Patch.swift").path, "-o", simPatch.path,
      ])
    try sign(simPatch)

    // 2. Load the same patch into a running host on this Mac with the same compiler.
    let hostDir = work.appendingPathComponent("host")
    try privateDir(hostDir)
    let macSDK = try step(
      "host", ["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], stdoutOnly: true)
    let macCommon = [
      "-sdk", macSDK, "-module-cache-path", hostDir.appendingPathComponent("cache").path,
    ]
    let host = hostDir.appendingPathComponent("Runner")
    try step(
      "host",
      ["/usr/bin/xcrun", "--sdk", "macosx", "swiftc"] + macCommon + hot + [
        "-parse-as-library", "-module-name", module, "-emit-executable", "-emit-module",
        "-emit-module-path", hostDir.appendingPathComponent(module + ".swiftmodule").path,
        work.appendingPathComponent(filename).path,
        work.appendingPathComponent("Runner.swift").path,
        "-o", host.path,
      ])
    let hostPatch = hostDir.appendingPathComponent("Patch.dylib")
    try step(
      "host",
      ["/usr/bin/xcrun", "--sdk", "macosx", "swiftc"] + macCommon + patchFlags + [
        "-module-name", "Patch", "-I", hostDir.path,
        work.appendingPathComponent("Patch.swift").path, "-o", hostPatch.path,
      ])
    try sign(hostPatch)
    let output = try step("load", [host.path, hostPatch.path], stdoutOnly: true)
    guard output == "1 2" else {
      throw Failure(
        stage: "load", message: "Expected the patched value \"1 2\", got \"\(output)\".")
    }
  }

  private static func sign(_ library: URL) throws {
    try step(
      "signing", ["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", library.path])
    try step("signing", ["/usr/bin/codesign", "--verify", "--strict", library.path])
  }

  @discardableResult
  private static func step(_ stage: String, _ args: [String], stdoutOnly: Bool = false) throws
    -> String
  {
    do {
      return try run(args, stdoutOnly: stdoutOnly)
    } catch {
      throw Failure(stage: stage, message: error.localizedDescription)
    }
  }
}
