import XCTest

@testable import CLI

final class UpdatesTests: XCTestCase {
  private let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  override func setUpWithError() throws {
    try privateDir(root)
    addTeardownBlock { [root] in try fm.removeItem(at: root) }
  }

  func testChannelsArePersistentAndStrict() throws {
    let directory = root.appendingPathComponent("settings")
    func client() -> Updates { Updates(directory: directory, prefix: nil) }
    XCTAssertEqual(try client().execute("channel")["branch"] as? String, "production")
    XCTAssertFalse(fm.fileExists(atPath: directory.path))
    for (name, branch) in [("dev", "development"), ("beta", "staging"), ("release", "production")] {
      let result = try client().execute("subscribe", channel: name)
      XCTAssertEqual(result["branch"] as? String, branch)
      XCTAssertThrowsError(try client().execute("subscribe", channel: "working"))
      XCTAssertEqual(try client().execute("channel")["channel"] as? String, name)
    }
    try Data("unexpected".utf8).write(to: directory.appendingPathComponent("channel"))
    XCTAssertThrowsError(try client().execute("check_update"))
    XCTAssertThrowsError(try client().execute("update"))
  }

  func testLocalChannelUpdateAndFailureIsolation() throws {
    let repo = root.appendingPathComponent("upstream")
    let prefix = root.appendingPathComponent("test install")
    let source = UpdateSource(repository: repo.absoluteString)
    let client = Updates(
      directory: root.appendingPathComponent("settings"), prefix: prefix,
      source: source, session: root.appendingPathComponent("session"))
    try privateDir(repo)
    func git(_ args: String...) throws -> String {
      try CLI.run(
        [
          "/usr/bin/git", "-c", "user.name=Fixture", "-c", "user.email=fixture@localhost",
          "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
        ] + args,
        directory: repo,
        environment: [
          "PATH": "/usr/bin:/bin", "HOME": root.path,
          "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
        ])
    }
    _ = try git("init", "-b", "staging")
    let installer = repo.appendingPathComponent("install.sh")
    // Stand in for a source build. The real updater must fetch a pinned
    // revision, run the installer in isolation and check its output.
    try Data(
      #"""
      set -eu
      share="$1/share/ios-reloaded"
      mkdir -p "$share" "$1/bin"
      git rev-parse HEAD > "$share/REVISION"
      for name in ReloadHook.swift LICENSE NOTICE; do echo fixture > "$share/$name"; done
      cp /usr/bin/true "$share/Loader.dylib"
      cat > "$1/bin/ios-reloaded" <<'CLI'
      #!/bin/bash
      test "$1" = channel || exit 1
      printf '{"installedRevision":"%s"}\n' "$(cat "$(dirname "$0")/../share/ios-reloaded/REVISION")"
      CLI
      chmod +x "$1/bin/ios-reloaded"
      """#.utf8
    ).write(to: installer)
    _ = try git("add", "install.sh")
    _ = try git("commit", "-m", "Test channel")
    let revision = try git("rev-parse", "HEAD")
    try CLI.run(["/bin/bash", installer.path, prefix.path], directory: repo)
    let receipt = prefix.appendingPathComponent("share/ios-reloaded/REVISION")
    let old = String(repeating: "a", count: 40)
    try Data(old.utf8).write(to: receipt)
    _ = try client.execute("subscribe", channel: "beta")
    let check = try client.execute("check_update")
    XCTAssertEqual(check["availableRevision"] as? String, revision)
    XCTAssertEqual(check["updateAvailable"] as? Bool, true)
    XCTAssertEqual(UpdateInstall.revision(prefix), old)
    try Data().write(to: client.session)
    XCTAssertThrowsError(try client.execute("update"))
    try fm.removeItem(at: client.session)
    XCTAssertThrowsError(
      try source.install(.beta, revision: old, prefix: prefix, session: client.session))
    try locked(root.appendingPathComponent("lock")) {
      XCTAssertThrowsError(try client.execute("update")) {
        XCTAssertTrue($0.localizedDescription.contains("checkout is busy"))
      }
    }
    XCTAssertEqual(UpdateInstall.revision(prefix), old)
    let update = try client.execute("update")
    XCTAssertEqual(update["updated"] as? Bool, true)
    XCTAssertEqual(update["installedRevision"] as? String, revision)
    XCTAssertEqual(try client.execute("update")["updated"] as? Bool, false)
    XCTAssertEqual(try client.execute("check_update")["updateAvailable"] as? Bool, false)
    _ = try git("switch", "-c", "development")
    try Data("exit 1".utf8).write(to: installer)
    _ = try git("commit", "-am", "Broken build")
    _ = try client.execute("subscribe", channel: "dev")
    XCTAssertThrowsError(try client.execute("update"))
    XCTAssertEqual(UpdateInstall.revision(prefix), revision)
    XCTAssertFalse(
      try fm.contentsOfDirectory(atPath: prefix.path).contains {
        $0.hasPrefix(".ios-reloaded-update-")
      })
  }
}
