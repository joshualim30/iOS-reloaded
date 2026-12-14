import XCTest

@testable import CLI

final class CompatibilityTests: XCTestCase {
  func testValidatedToolchainWithDriverBanner() {
    let toolchain = Compatibility(
      xcode: "Xcode 27.1\nBuild version 27A9269",
      swift: "swift-driver version: 1.168.6 Apple Swift version 6.4 (build)\nTarget: arm64")
    XCTAssertTrue(toolchain.tested)
    XCTAssertTrue(toolchain.compatible)
    XCTAssertTrue(toolchain.enabled)
    XCTAssertEqual(toolchain.guidance, "")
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
      XCTAssertTrue(toolchain.enabled)
      XCTAssertTrue(toolchain.guidance.contains("./verify"))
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

  func testDiagnosticsSurviveVerboseBuildLogs() {
    let message = "Demo.swift:3:1: error: cannot find variable"
    XCTAssertEqual(diagnosticSummary(message + "\n" + String(repeating: "a", count: 4000)), message)
    XCTAssertEqual(diagnosticSummary("build failed"), "build failed")
  }
}
