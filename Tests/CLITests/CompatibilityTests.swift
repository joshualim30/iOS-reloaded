import XCTest
@testable import CLI

final class CompatibilityTests: XCTestCase {
  func testUnknownVersions() {
    let swift = "Apple Swift version 6.4 (build)"
    XCTAssertTrue(Compatibility(xcode: "Xcode 27.1\nBuild version 27A9269", swift: swift).tested)
    XCTAssertFalse(Compatibility(xcode: "Xcode 27.10", swift: swift).tested)
    XCTAssertFalse(Compatibility(xcode: "Xcode 27.1", swift: "Apple Swift version 6.40 (build)").tested)
  }

  func testDiagnosticsSurviveVerboseBuildLogs() {
    let message = "Demo.swift:3:1: error: cannot find variable"
    XCTAssertEqual(diagnosticSummary(message + "\n" + String(repeating: "a", count: 4000)), message)
    XCTAssertEqual(diagnosticSummary("build failed"), "build failed")
  }
}
