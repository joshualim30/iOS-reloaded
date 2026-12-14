import XCTest

@testable import CLI

final class CompatibilityTests: XCTestCase {
  func testValidatedToolchainWithDriverBanner() {
    let toolchain = Compatibility(
      xcode: "Xcode 27.1\nBuild version 27A9269",
      swift: "swift-driver version: 1.168.6 Apple Swift version 6.4 (build)\nTarget: arm64")
    XCTAssertTrue(toolchain.tested)
    XCTAssertTrue(toolchain.compatible)
  }

  func testCompatibleFamilyIsDistinctFromLocalValidation() {
    for (xcode, swift) in [
      ("27.0", "6.4"), ("27.10", "6.4"), ("27.1.2", "6.4.12"), ("27.1", "6.4.1"),
      ("27.2", "6.4.2"),
    ] {
      let toolchain = Compatibility(
        xcode: "Xcode \(xcode)", swift: "Apple Swift version \(swift) (build)")
      XCTAssertFalse(toolchain.tested)
      XCTAssertTrue(toolchain.compatible)
    }
  }

  func testRejectsOtherSeriesAndMalformedVersions() {
    for xcode in ["26.1", "28.0", "270.1", "27.", "27.1beta", "27.1.2.3"] {
      XCTAssertFalse(
        Compatibility(xcode: "Xcode \(xcode)", swift: "Apple Swift version 6.4 (build)").compatible,
        xcode)
    }
    for swift in ["6.3", "6.5", "6.40", "6.4.", "6.4.1beta", "6.4.1.2"] {
      XCTAssertFalse(
        Compatibility(xcode: "Xcode 27.1", swift: "Apple Swift version \(swift) (build)")
          .compatible, swift)
    }
    XCTAssertFalse(
      Compatibility(xcode: "Xcode 27.1", swift: "Swift version 6.4 (build)").compatible)
  }

  func testProbeKeyUsesBuildVersionAndCompiler() {
    let a = ToolchainProbe.key(
      xcode: "Xcode 27.2\nBuild version 27B52", swift: "Apple Swift version 6.4.2 (build)")
    let b = ToolchainProbe.key(
      xcode: "Xcode 27.2\nBuild version 27B53", swift: "Apple Swift version 6.4.2 (build)")
    let c = ToolchainProbe.key(
      xcode: "Xcode 27.2\nBuild version 27B52", swift: "Apple Swift version 6.4.3 (build)")
    XCTAssertNotEqual(a, b)
    XCTAssertNotEqual(a, c)
    XCTAssertEqual(
      a,
      ToolchainProbe.key(
        xcode: "Xcode 27.2\nBuild version 27B52", swift: "Apple Swift version 6.4.2 (build)"))
  }

  func testCachedResultIsReusedAndFailureReportsDiagnostics() throws {
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    try FileManager.default.createDirectory(
      at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let xcode = "Xcode 99.0\nBuild version 99A1"
    let swift = "Apple Swift version 9.9 (build)"
    let key = ToolchainProbe.key(xcode: xcode, swift: swift)
    let saved = ToolchainProbe(
      key: key, passed: false, stage: "load", diagnostics: "error: symbol not found",
      date: Date(timeIntervalSince1970: 0))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(saved).write(to: cache.appendingPathComponent(key + ".json"))
    let toolchain = Compatibility(xcode: xcode, swift: swift)
    XCTAssertEqual(try toolchain.probe(cache: cache), saved)
    XCTAssertFalse(toolchain.compatible)
    if Compatibility.forced { return }
    XCTAssertThrowsError(try toolchain.requireEnabled(cache: cache)) { error in
      let message = error.localizedDescription
      XCTAssertTrue(message.contains("load step"), message)
      XCTAssertTrue(message.contains("error: symbol not found"), message)
      XCTAssertTrue(message.contains("IOS_RELOADED_ALLOW_UNTESTED=1"), message)
    }
  }

  func testProbePassesWithSelectedToolchain() throws {
    let result = ToolchainProbe.execute(key: "test")
    XCTAssertTrue(result.passed, "\(result.stage ?? "") \(result.diagnostics ?? "")")
  }

  func testDiagnosticsSurviveVerboseBuildLogs() {
    let message = "Demo.swift:3:1: error: cannot find variable"
    XCTAssertEqual(diagnosticSummary(message + "\n" + String(repeating: "a", count: 4000)), message)
    XCTAssertEqual(diagnosticSummary("build failed"), "build failed")
  }
}
