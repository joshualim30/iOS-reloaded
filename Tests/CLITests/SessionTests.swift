import XCTest

@testable import CLI

final class SessionTests: XCTestCase {
  func testAuthenticationBindsAllFields() {
    let tag = sign("token", "session", "request", "hash")
    XCTAssertEqual(tag.count, 64)
    XCTAssertNotEqual(tag, sign("other", "session", "request", "hash"))
    XCTAssertNotEqual(tag, sign("token", "other", "request", "hash"))
    XCTAssertNotEqual(tag, sign("token", "session", "other", "hash"))
    XCTAssertNotEqual(tag, sign("token", "session", "request", "other"))
  }
  func testByteExactChanges() {
    let old = ["a": "é", "b": "same", "c": "deleted"]
    let new = ["a": "e\u{0301}", "b": "same", "d": "added"]
    XCTAssertEqual(old["a"], new["a"])
    XCTAssertEqual(Config.changedInputs(old, new), ["a", "c", "d"])
    XCTAssertTrue(Config.changedInputs(old, old).isEmpty)
  }

  func testSnapshot() throws {
    let c = Config(
      module: "Demo", bundle: "demo", simulator: "", loader: "", sources: ["Fixtures/Demo/App"],
      build: [], watch: ["Fixtures/Demo/Info.plist"])
    let files = try c.snapshot()
    XCTAssertTrue(files.keys.contains { $0.hasSuffix("ScoreView.swift") })
    XCTAssertEqual(files.first { $0.key.hasSuffix("Info.plist") }?.value.count, 64)
  }
}

extension SessionTests {
  func testWatchOnlySwiftFilesAreNeverPatched() throws {
    let config = Config(
      module: "Demo", bundle: "demo", simulator: "", loader: "", sources: ["Fixtures/Demo/App"],
      build: [], watch: ["Integration/ReloadHook.swift"])
    let files = try config.snapshot()
    let hook = try XCTUnwrap(files.keys.first { $0.hasSuffix("/ReloadHook.swift") })
    XCTAssertEqual(files[hook]?.count, 64)
    XCTAssertFalse(config.isPatchSource(hook))
    XCTAssertTrue(
      config.isPatchSource(root.appendingPathComponent("Fixtures/Demo/App/ScoreView.swift").path))
    XCTAssertFalse(
      config.isPatchSource(
        root.appendingPathComponent("Fixtures/Demo/AppTests/ScoreView.swift").path))
  }

  func testReplayRejectsCopiedSessionAndModifiedImage() throws {
    let id = UUID().uuidString
    let file = fm.temporaryDirectory.appendingPathComponent(id + ".dylib")
    defer { try? fm.removeItem(at: file) }
    let name = file.lastPathComponent
    let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    var session = Session(
      id: id, token: "test", directory: "/tmp/ios-reloaded-" + id, fingerprint: "",
      pid: 42, applied: [:], patches: [name], owner: root.path, digests: [name: hash])
    try session.validate()
    try Data("abc".utf8).write(to: file)
    XCTAssertEqual(try session.verifiedBytes(file).1, hash)
    try Data("changed".utf8).write(to: file)
    XCTAssertThrowsError(try session.verifiedBytes(file))
    session.owner = root.path + "-copy"
    XCTAssertThrowsError(try session.validate())
    session.owner = root.path
    session.patches = ["../" + name]
    XCTAssertThrowsError(try session.validate())
  }
}

extension SessionTests {
  func testTemporaryDirectoryAliases() throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let file = dir.appendingPathComponent("Demo.swift")
    try Data("struct Demo {}".utf8).write(to: file)
    let config = Config(
      module: "Demo", bundle: "demo", simulator: "", loader: "",
      sources: [dir.path], build: [])
    let path = try XCTUnwrap(config.snapshot().keys.first)
    XCTAssertTrue(config.isPatchSource(path))
    if path.hasPrefix("/var/") { XCTAssertTrue(config.isPatchSource("/private" + path)) }
  }
}

extension SessionTests {
  func testRetirementChecksInboxIdentity() throws {
    let id = UUID().uuidString
    let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: parent) }
    let dir = parent.appendingPathComponent("tmp/ios-reloaded-" + id)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let s = Session(
      id: id, token: "", directory: dir.path, fingerprint: "", pid: 42,
      applied: [:], patches: [])
    let ready = dir.appendingPathComponent("ready.json")
    for mismatch in [["session": id, "pid": 43], ["session": "other", "pid": 42]] as [ResultMap] {
      try json(mismatch).write(to: ready)
      s.retire()
      XCTAssertTrue(fm.fileExists(atPath: ready.path))
    }
    try json(["session": id, "pid": 42]).write(to: ready)
    s.retire()
    XCTAssertFalse(fm.fileExists(atPath: dir.path))
  }
}

final class DiscoveryTests: XCTestCase {
  func testRequireUnambiguousChoice() throws {
    XCTAssertEqual(try XcodeApp.select(nil, ["A"], "scheme"), "A")
    XCTAssertEqual(try XcodeApp.select("B", ["A", "B"], "scheme"), "B")
    XCTAssertThrowsError(try XcodeApp.select(nil, ["A", "B"], "scheme"))
    XCTAssertThrowsError(try XcodeApp.select("C", ["A"], "scheme"))
    XCTAssertThrowsError(try XcodeApp.select(nil, [], "scheme"))
  }

  func testSkipGeneratedAndNestedContainers() throws {
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: base) }
    for path in [
      "Apps/My App.xcodeproj/project.xcworkspace", "Workspace.xcworkspace",
      ".build/A.xcodeproj", "Pods/B.xcodeproj", "DerivedData/C.xcodeproj",
    ] {
      try fm.createDirectory(
        at: base.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    try fm.createSymbolicLink(
      at: base.appendingPathComponent("Linked"),
      withDestinationURL: base.appendingPathComponent("Apps"))
    XCTAssertEqual(
      try XcodeApp.containers(in: base), ["Apps/My App.xcodeproj", "Workspace.xcworkspace"])
  }
}
