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
  var tested: Bool { xcodeLine == "Xcode 27.1" && swiftVersion == "6.4" }
  var compatible: Bool {
    xcodeLine.wholeMatch(of: #/Xcode 27\.[0-9]+(?:\.[0-9]+)?/#) != nil
      && swiftVersion?.wholeMatch(of: #/6\.4(?:\.[0-9]+)?/#) != nil
  }
  var enabled: Bool { compatible || env["IOS_RELOADED_ALLOW_UNTESTED"] == "1" }
  var guidance: String {
    if tested { return "" }
    return compatible
      ? "Compatible version family. Only Xcode 27.1 with Apple Swift 6.4 was validated locally. Run ./verify with this toolchain."
      : Self.guidance
  }
  static let guidance =
    "Untested Xcode or Swift. Use a normal build. To evaluate locally, rebuild this tool and loader with the selected Xcode, run ./verify, then set IOS_RELOADED_ALLOW_UNTESTED=1."
}

func diagnosticSummary(_ text: String) -> String {
  let errors = text.split(whereSeparator: \.isNewline).lazy.filter {
    $0.contains("error:") || $0.contains("fatal error:")
  }.prefix(8).map { String($0.prefix(500)) }
  return errors.isEmpty
    ? String(text.suffix(3200)) : String(errors.joined(separator: "\n").prefix(3200))
}
