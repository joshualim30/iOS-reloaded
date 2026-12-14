import Foundation

struct Busy: LocalizedError {
  var errorDescription: String? { "Another operation or session owns this simulator. Retry later." }
}

// A GUI agent and a terminal can have different TMPDIRs. Use the user-wide
// Darwin directory for leases, and never unlink a lock inode beneath waiters.
struct SimulatorLease {
  let file: URL
  let owner: URL

  init(simulator: String, owner: URL = stateFile, directory: URL? = nil) throws {
    guard let id = UUID(uuidString: simulator) else { throw Problem("Invalid simulator UDID.") }
    let base: URL
    if let directory {
      base = directory
    } else {
      var path = [CChar](repeating: 0, count: Int(PATH_MAX))
      let size = confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count)
      guard size > 0, size <= path.count else {
        throw Problem("Cannot locate user temp directory.")
      }
      base = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(
        "ios-reloaded-\(getuid())")
    }
    try privateDir(base)
    self.file = base.appendingPathComponent(id.uuidString)
    self.owner = owner
  }

  // The worktree lock always comes first. Hold the simulator lock through
  // the operation, including cleanup, so expiry cannot interrupt a build.
  static let lifetime: TimeInterval = 300
  private struct Claim: Codable {
    let path: String
    let agent: String?
    let expires: Date?
  }

  private func current() throws -> Claim? {
    guard fm.fileExists(atPath: file.path) else { return nil }
    let data = try Data(contentsOf: file)
    // Older sessions stored just the absolute session path.
    let claim =
      data.first == 47
      ? Claim(path: String(decoding: data, as: UTF8.self), agent: nil, expires: nil)
      : try JSONDecoder().decode(Claim.self, from: data)
    return fm.fileExists(atPath: claim.path) ? claim : nil
  }

  private func save(agent: String?, now: Date) throws {
    let claim = Claim(
      path: owner.path, agent: agent,
      expires: agent == nil ? nil : now.addingTimeInterval(Self.lifetime))
    try JSONEncoder().encode(claim).write(to: file, options: .atomic)
  }

  enum Action: String { case start, acquire, apply, release, stop }

  func perform(
    _ action: Action, agent: String?, clock: () -> Date = Date.init,
    body: () throws -> ResultMap
  ) throws -> ResultMap {
    try locked(file.appendingPathExtension("lock"), wait: false) {
      let claim = try current()
      let local = claim?.path == owner.path
      let expired = claim?.expires.map { $0 <= clock() } ?? false
      let mine = local && claim?.agent == agent && !expired
      switch action {
      case .release, .stop:
        if action == .release && (!mine || agent == nil) {
          throw Problem("No active turn owned by this agent.")
        }
        if local && !expired && claim?.agent != nil && !mine { throw Busy() }
        let result = try body()
        if local { try fm.removeItem(at: file) }
        return result
      case .apply:
        guard mine || (local && claim?.agent == nil) else {
          if claim != nil && !expired { throw Busy() }
          throw Problem("No active reservation. Run start or acquire first.")
        }
      case .acquire:
        guard agent != nil else { throw Problem("Set IOS_RELOADED_AGENT to a unique agent ID.") }
        if mine {
          try save(agent: agent, now: clock())
          return ["ok": true, "tier": "renewed", "turnSeconds": Int(Self.lifetime)]
        }
        if claim != nil && !expired { throw Busy() }
      case .start:
        if claim != nil && !expired && !(local && claim?.agent == nil) { throw Busy() }
      }
      let holder = action == .apply ? claim?.agent : (action == .acquire ? agent : nil)
      var result = try body()
      try save(agent: holder, now: clock())
      if holder != nil {
        result["turnSeconds"] = Int(Self.lifetime)
      }
      return result
    }
  }

  func status(agent: String?) throws -> ResultMap {
    try locked(file.appendingPathExtension("lock"), wait: false) {
      guard let claim = try current() else { return ["reservation": "free"] }
      let local = claim.path == owner.path
      guard let expiry = claim.expires else {
        return ["reservation": local ? "session" : "busy"]
      }
      let remaining = Int(ceil(expiry.timeIntervalSinceNow))
      guard remaining > 0 else { return ["reservation": "free"] }
      return [
        "reservation": local && claim.agent == agent ? "owned" : "busy",
        "turnSeconds": remaining,
      ]
    }
  }
}
