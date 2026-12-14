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

  private let toolchain = Compatibility(
    xcode: "Xcode 99.0\nBuild version 99A1", swift: "Apple Swift version 9.9 (build)")
  private let cache = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private var receipt: URL {
    let key = ToolchainProbe.key(xcode: toolchain.xcode, swift: toolchain.swift)
    return cache.appendingPathComponent(key + ".json")
  }

  override func tearDown() {
    try? fm.removeItem(at: cache)
    super.tearDown()
  }

  private func probe(pass: Bool, refresh: Bool = false) throws -> ToolchainProbe {
    try ToolchainProbe.result(
      xcode: toolchain.xcode, swift: toolchain.swift, refresh: refresh, cache: cache
    ) { key in
      ToolchainProbe(
        key: key, passed: pass, stage: pass ? nil : "load",
        diagnostics: pass ? nil : "error: symbol not found", date: Date(timeIntervalSince1970: 0))
    }
  }

  func testOnlySuccessesAreReused() throws {
    let first = try probe(pass: true)
    XCTAssertEqual(try probe(pass: false), first)
    let failure = try probe(pass: false, refresh: true)
    XCTAssertFalse(failure.passed)
    XCTAssertFalse(fm.fileExists(atPath: receipt.path))
    let message = toolchain.failure(failure)
    XCTAssertTrue(message.contains("load step"), message)
    XCTAssertTrue(message.contains("error: symbol not found"), message)
    XCTAssertTrue(message.contains("IOS_RELOADED_ALLOW_UNTESTED=1"), message)
    XCTAssertTrue(try probe(pass: true).passed)
  }

  func testCacheIsValidatedBeforeAHit() throws {
    _ = try probe(pass: true)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.path)
    XCTAssertThrowsError(try probe(pass: false)) {
      XCTAssertTrue($0.localizedDescription.contains("private directory"))
    }
  }

  func testCachedSymlinkIsIgnored() throws {
    _ = try probe(pass: true)
    let original = cache.appendingPathComponent("original")
    try fm.moveItem(at: receipt, to: original)
    try fm.createSymbolicLink(at: receipt, withDestinationURL: original)
    XCTAssertFalse(try probe(pass: false).passed)
  }

  func testMissingSDKReportsStageAndInvalidatesOnlyOnCLIRefresh() throws {
    _ = try probe(pass: true)
    let original = try Data(contentsOf: receipt)
    for location: URL? in [nil, cache] {
      let report = try toolchain.doctor(
        simulatorService: true, disabled: false, cache: location, forced: false,
        sdkVersion: { throw Problem("missing Simulator SDK") })
      XCTAssertEqual(report["ok"] as? Bool, false)
      let result = try XCTUnwrap(report["capabilityProbe"] as? ResultMap)
      XCTAssertEqual(result["stage"] as? String, "simulator")
      XCTAssertEqual(result["diagnostics"] as? String, "missing Simulator SDK")
      if location == nil { XCTAssertEqual(try Data(contentsOf: receipt), original) }
    }
    XCTAssertFalse(fm.fileExists(atPath: receipt.path))
    XCTAssertTrue(try probe(pass: true).passed)
  }

  func testDisabledAndForcedDoctorSkipProbe() throws {
    for disabled in [true, false] {
      let report = try toolchain.doctor(
        simulatorService: true, disabled: disabled, cache: cache, forced: !disabled,
        sdkVersion: { "27.1" })
      XCTAssertEqual(report["ok"] as? Bool, !disabled)
      XCTAssertNil(report["capabilityProbe"])
      XCTAssertFalse(fm.fileExists(atPath: cache.path))
    }
  }

  func testParsedOutputIgnoresWarningsButKeepsErrors() throws {
    let output = try CLI.run(
      ["/bin/sh", "-c", "echo '1 2'; echo note >&2"], stdoutOnly: true)
    XCTAssertEqual(output, "1 2")
    XCTAssertThrowsError(
      try CLI.run(
        ["/bin/sh", "-c", "echo 'error: SDK unavailable' >&2; exit 1"], stdoutOnly: true)
    ) {
      XCTAssertTrue($0.localizedDescription.contains("error: SDK unavailable"))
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
