import Foundation

enum UpdateChannel: String, CaseIterable {
  case release, beta, dev

  var branch: String {
    switch self {
    case .release: "production"
    case .beta: "staging"
    case .dev: "development"
    }
  }
}

struct Updates {
  var directory = machine.appendingPathComponent("updates")
  var prefix: URL? = UpdateInstall.runningPrefix
  var source = UpdateSource()
  var session = stateFile
  private var preference: URL { directory.appendingPathComponent("channel") }

  private func selected() throws -> UpdateChannel {
    guard fm.fileExists(atPath: preference.path) else { return .release }
    let text = try String(contentsOf: preference, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let channel = UpdateChannel(rawValue: text) else {
      throw Problem("Invalid saved channel. Run subscribe release, beta or dev.")
    }
    return channel
  }

  private func status(_ channel: UpdateChannel) -> ResultMap {
    var result: ResultMap = ["ok": true, "channel": channel.rawValue, "branch": channel.branch]
    let recorded = prefix.flatMap(UpdateInstall.revision)
    result["installedRevision"] = recorded ?? "unknown"
    result["managedInstall"] = recorded != nil
    return result
  }

  func execute(_ operation: String, channel name: String? = nil) throws -> ResultMap {
    switch operation {
    case "channel": return try status(selected())
    case "check_update":
      let channel = try selected()
      var result = status(channel)
      let revision = try source.latest(channel)
      result["availableRevision"] = revision
      if let installed = result["installedRevision"] as? String, UpdateInstall.isCommit(installed) {
        result["updateAvailable"] = installed != revision
      } else {
        result["updateAvailable"] = NSNull()
      }
      return result
    case "subscribe":
      guard let channel = UpdateChannel(rawValue: name ?? "") else {
        throw Problem("Choose an update channel: release, beta or dev.")
      }
      return try withLock {
        try (channel.rawValue + "\n").write(to: preference, atomically: true, encoding: .utf8)
        return status(channel)
      }
    case "update":
      guard !disabled() else { throw Problem("Updates disabled while hot reload is disabled.") }
      guard let prefix, UpdateInstall.revision(prefix) != nil else {
        throw Problem("Run the installed CLI. Install this version once with ./install.sh first.")
      }
      return try withLock {
        guard !fm.fileExists(atPath: session.path) else {
          throw Problem("Stop the current session before updating.")
        }
        let channel = try selected()
        let revision = try source.latest(channel)
        let changed = UpdateInstall.revision(prefix) != revision
        if changed {
          try source.install(channel, revision: revision, prefix: prefix, session: session)
        }
        var result = status(channel)
        result["updated"] = changed
        result["restartRequired"] = changed
        return result
      }
    default: throw Problem("Unknown update command.")
    }
  }

  private func withLock(_ body: () throws -> ResultMap) throws -> ResultMap {
    try privateDir(directory)
    do {
      return try locked(directory.appendingPathComponent("lock"), wait: false, body)
    } catch is Busy { throw Problem("An update is already running. Retry later.") }
  }
}

// Network operations use the tool's upstream, never the app's origin or a
// caller-supplied ref. The repository parameter is for local test fixtures.
struct UpdateSource {
  var repository = "https://github.com/joshualim30/iOS-reloaded.git"

  // Keep project Git configuration, hooks, build flags and credentials out of
  // the update. Preserve the Xcode selection for the local SwiftSyntax build.
  private var environment: [String: String] {
    var values = env.filter {
      ["HOME", "USER", "LOGNAME", "TMPDIR", "DEVELOPER_DIR", "TOOLCHAINS", "CFFIXED_USER_HOME"]
        .contains($0.key)
    }
    values["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    values["GIT_CONFIG_NOSYSTEM"] = "1"
    values["GIT_CONFIG_GLOBAL"] = "/dev/null"
    values["GIT_TERMINAL_PROMPT"] = "0"
    return values
  }

  private func git(_ args: [String], in directory: URL) throws -> String {
    try run(
      ["/usr/bin/git", "-c", "core.hooksPath=/dev/null"] + args,
      stdoutOnly: true, directory: directory, environment: environment)
  }

  func latest(_ channel: UpdateChannel) throws -> String {
    let ref = "refs/heads/" + channel.branch
    let listing = try git(
      ["ls-remote", "--exit-code", "--refs", repository, ref],
      in: URL(fileURLWithPath: "/"))
    let fields = listing.components(separatedBy: "\t")
    guard fields.count == 2, fields[1] == ref, UpdateInstall.isCommit(fields[0]) else {
      throw Problem("Cannot resolve the \(channel.branch) branch.")
    }
    return fields[0]
  }

  func install(_ channel: UpdateChannel, revision: String, prefix: URL, session: URL) throws {
    let work = fm.temporaryDirectory.appendingPathComponent(
      "ios-reloaded-source-" + UUID().uuidString)
    try privateDir(work)
    defer { try? fm.removeItem(at: work) }
    let checkout = work.appendingPathComponent("checkout")
    _ = try git(
      [
        "clone", "--quiet", "--depth=1", "--single-branch", "--no-tags",
        "--branch", channel.branch, repository, checkout.path,
      ], in: work)
    guard try git(["rev-parse", "HEAD"], in: checkout) == revision else {
      throw Problem("The channel moved during download. Check for updates and retry.")
    }

    // Stage on the destination filesystem. Never run an installer against
    // the live prefix until we know the CLI and matching loader both work.
    let staged = prefix.appendingPathComponent(".ios-reloaded-update-" + UUID().uuidString)
    try privateDir(staged)
    var keepBackup = false
    defer { if !keepBackup { try? fm.removeItem(at: staged) } }
    try run(
      ["/bin/bash", "./install.sh", staged.path], directory: checkout, environment: environment)
    guard UpdateInstall.revision(staged) == revision else {
      throw Problem(
        "The channel needs a compatible installer with a matching revision. Installation unchanged."
      )
    }
    try run(
      [
        "/usr/bin/codesign", "--verify", "--strict",
        staged.appendingPathComponent("share/ios-reloaded/Loader.dylib").path,
      ],
      directory: work, environment: environment)
    let identity = try run(
      [staged.appendingPathComponent("bin/ios-reloaded").path, "channel"],
      stdoutOnly: true, directory: work, environment: environment)
    guard let result = try JSONSerialization.jsonObject(with: Data(identity.utf8)) as? ResultMap,
      result["installedRevision"] as? String == revision
    else { throw Problem("Updated CLI failed its installation check.") }
    // A start or acquire could have begun while we built the new version.
    // Take the same checkout lock for the short exchange, then recheck.
    let checkoutHome = session.deletingLastPathComponent()
    try privateDir(checkoutHome)
    do {
      try locked(checkoutHome.appendingPathComponent("lock"), wait: false) {
        guard !disabled(), !fm.fileExists(atPath: session.path) else {
          throw Problem("Hot reload was disabled or a session started. Installation unchanged.")
        }
        try UpdateInstall.replace(prefix: prefix, staged: staged, revision: revision)
      }
    } catch is Busy {
      throw Problem("This checkout is busy. Stop its session and retry.")
    } catch let failure as UpdateInstall.RollbackFailure {
      keepBackup = true
      throw failure
    }
  }
}
