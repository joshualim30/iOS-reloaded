import XCTest

@testable import CLI

final class UpdateInstallTests: XCTestCase {
  private let root = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString)
  private var prefix: URL { root.appendingPathComponent("live install") }
  private var staged: URL { root.appendingPathComponent("staged") }
  private let old = String(repeating: "a", count: 40)
  private let new = String(repeating: "b", count: 40)
  private let paths =
    ["bin/ios-reloaded"]
    + ["Loader.dylib", "ReloadHook.swift", "LICENSE", "NOTICE", "REVISION"]
    .map { "share/ios-reloaded/" + $0 }

  private func contents(_ path: String, _ revision: String) -> Data {
    Data((path.hasSuffix("/REVISION") ? revision + "\n" : revision + path).utf8)
  }

  override func setUpWithError() throws {
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { [root] in try fm.removeItem(at: root) }
    for (dir, revision) in [(prefix, old), (staged, new)] {
      for path in paths {
        let file = dir.appendingPathComponent(path)
        try fm.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents(path, revision).write(to: file)
      }
      let executable = dir.appendingPathComponent("bin/ios-reloaded")
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }
    try Data("keep".utf8).write(to: prefix.appendingPathComponent("share/ios-reloaded/local.txt"))
  }

  private func check(_ dir: URL, _ revision: String) throws {
    for path in paths {
      let file = dir.appendingPathComponent(path)
      XCTAssertEqual(try Data(contentsOf: file), contents(path, revision), path)
    }
    XCTAssertTrue(fm.isExecutableFile(atPath: dir.appendingPathComponent("bin/ios-reloaded").path))
    let extra = prefix.appendingPathComponent("share/ios-reloaded/local.txt")
    XCTAssertEqual(try Data(contentsOf: extra), Data("keep".utf8))
  }

  func testExchangesOnlyInstalledFiles() throws {
    try UpdateInstall.replace(prefix: prefix, staged: staged, revision: new)
    try check(prefix, new)
    try check(staged, old)
  }

  func testMissingStagedFilePreservesInstall() throws {
    try fm.removeItem(at: staged.appendingPathComponent("share/ios-reloaded/NOTICE"))
    XCTAssertThrowsError(try UpdateInstall.replace(prefix: prefix, staged: staged, revision: new))
    try check(prefix, old)
  }

  func testFailureAtExecutableRestoresEarlierFiles() throws {
    try XCTSkipIf(getuid() == 0, "Root can write to read-only directories.")
    let bin = prefix.appendingPathComponent("bin").path
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bin)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin) }
    XCTAssertThrowsError(try UpdateInstall.replace(prefix: prefix, staged: staged, revision: new)) {
      XCTAssertTrue($0.localizedDescription.contains("bin/ios-reloaded"))
    }
    try check(prefix, old)
    try check(staged, new)
  }

  func testLiveSymlinkPreservesInstall() throws {
    let share = prefix.appendingPathComponent("share/ios-reloaded")
    let outside = root.appendingPathComponent("outside")
    try fm.moveItem(at: share, to: outside)
    try fm.createSymbolicLink(at: share, withDestinationURL: outside)
    XCTAssertThrowsError(try UpdateInstall.replace(prefix: prefix, staged: staged, revision: new))
    XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: share.path), outside.path)
    try check(prefix, old)
  }

  func testMismatchedReceiptPreservesInstall() throws {
    let requested = String(repeating: "c", count: 40)
    XCTAssertThrowsError(
      try UpdateInstall.replace(prefix: prefix, staged: staged, revision: requested))
    try check(prefix, old)
  }
}
