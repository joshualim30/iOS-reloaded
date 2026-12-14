import Foundation

struct Compatibility {
  let xcode: String
  let swift: String
  static func current() throws -> Self {
    try Self(xcode: run(["/usr/bin/xcodebuild", "-version"]),
             swift: run(["/usr/bin/xcrun", "swiftc", "--version"]))
  }
  var tested: Bool {
    xcode.split(whereSeparator: \.isNewline).first == "Xcode 27.1"
      && swift.contains("Apple Swift version 6.4 ")
  }
  var enabled: Bool { tested || env["IOS_RELOADED_ALLOW_UNTESTED"] == "1" }
  static let guidance = "Untested Xcode or Swift. Use a normal build. To evaluate locally, rebuild this tool and loader with the selected Xcode, run ./verify, then set IOS_RELOADED_ALLOW_UNTESTED=1."
}

func diagnosticSummary(_ text: String) -> String {
  let errors = text.split(whereSeparator: \.isNewline).lazy.filter {
    $0.contains("error:") || $0.contains("fatal error:")
  }.prefix(8).map { String($0.prefix(500)) }
  return errors.isEmpty ? String(text.suffix(3200)) : String(errors.joined(separator: "\n").prefix(3200))
}
