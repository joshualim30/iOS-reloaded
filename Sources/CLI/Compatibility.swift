import Foundation

struct Compatibility {
  let xcode: String
  let swift: String
  static func current(builder: String? = XcodeApp.builder) throws -> Self {
    try Self(
      xcode: run(XcodeApp.tool(builder) + ["-version"], stdoutOnly: true),
      swift: run(["/usr/bin/xcrun", "swiftc", "--version"]))
  }
  private var xcodeLine: Substring { xcode.prefix { !$0.isNewline } }
  private var swiftVersion: Substring? {
    // swiftc can prefix its version with a swift-driver banner.
    swift.firstMatch(of: #/(?:^|\s)Apple Swift version (\S+)/#)?.1
  }
  /// Information only: the pair the project was validated with end to end.
  var tested: Bool { xcodeLine == "Xcode 27.1" && swiftVersion == "6.4" }
  /// Information only: the version family the project expects to work with.
  /// The capability probe decides whether hot reload is enabled.
  var compatible: Bool {
    xcodeLine.wholeMatch(of: #/Xcode 27\.[0-9]+(?:\.[0-9]+)?/#) != nil
      && swiftVersion?.wholeMatch(of: #/6\.4(?:\.[0-9]+)?/#) != nil
  }
  static var forced: Bool { env["IOS_RELOADED_ALLOW_UNTESTED"] == "1" }

  /// The cached capability probe for this toolchain, run on first use.
  func probe(refresh: Bool = false, cache: URL = ToolchainProbe.cacheDirectory) throws
    -> ToolchainProbe
  {
    try ToolchainProbe.result(xcode: xcode, swift: swift, refresh: refresh, cache: cache)
  }

  /// Hot reload is enabled when the probe passes, or when forced by the override.
  /// A forced session skips the probe.
  func requireEnabled(cache: URL = ToolchainProbe.cacheDirectory) throws {
    if Self.forced { return }
    let result = try probe(cache: cache)
    guard result.passed else { throw Problem(failure(result)) }
  }

  func failure(_ result: ToolchainProbe) -> String {
    let name = xcode.split(whereSeparator: \.isNewline).joined(separator: ", ")
    let compiler = swift.split(whereSeparator: \.isNewline).first.map(String.init) ?? swift
    return
      "The toolchain capability probe failed at the \(result.stage ?? "unknown") step for \(name) (\(compiler)). Use a normal build. Run doctor to probe again after changing Xcode, or set IOS_RELOADED_ALLOW_UNTESTED=1 to force hot reload. Diagnostics: \(result.diagnostics ?? "none")"
  }

  func guidance(_ result: ToolchainProbe?) -> String {
    if Self.forced { return "IOS_RELOADED_ALLOW_UNTESTED=1 forces hot reload without the probe." }
    guard let result else { return "" }
    if !result.passed { return failure(result) }
    return tested
      ? ""
      : "The capability probe passed. Only Xcode 27.1 with Apple Swift 6.4 was validated end to end. Run ./verify with this toolchain for full coverage."
  }
}

func diagnosticSummary(_ text: String) -> String {
  let errors = text.split(whereSeparator: \.isNewline).lazy.filter {
    $0.contains("error:") || $0.contains("fatal error:")
  }.prefix(8).map { String($0.prefix(500)) }
  return errors.isEmpty
    ? String(text.suffix(3200)) : String(errors.joined(separator: "\n").prefix(3200))
}
