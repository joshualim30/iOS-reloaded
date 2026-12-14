import CryptoKit
import Engine
import Foundation
import Transformer

struct Session: Codable {
  let id, token, directory, fingerprint: String
  let pid: Int32
  var applied: [String: String]
  var patches: [String]
  var simulator, owner, installedApp: String?
  var digests: [String: String]?
  var requiresRebuild, frozen: Bool?
  var inbox: URL { URL(fileURLWithPath: directory) }
  var bundle: String?
  var live: Bool { kill(pid, 0) == 0 && matchesInbox(inbox) }
  func matchesInbox(_ folder: URL) -> Bool {
    guard let ready = try? Data(contentsOf: folder.appendingPathComponent("ready.json")),
      let info = try? JSONSerialization.jsonObject(with: ready) as? ResultMap
    else { return false }
    return info["session"] as? String == id && info["pid"] as? Int32 == pid
  }
  static func read() throws -> Self {
    guard fm.fileExists(atPath: stateFile.path) else {
      throw Problem("No session. Run start first.")
    }
    let session = try JSONDecoder().decode(Self.self, from: Data(contentsOf: stateFile))
    try session.validate()
    return session
  }
  func validate() throws {
    guard
      owner == root.path
        || (owner == nil && applied.keys.contains { $0.hasPrefix(root.path + "/") }),
      pid > 1, UUID(uuidString: id) != nil, inbox.lastPathComponent == "ios-reloaded-" + id,
      inbox.deletingLastPathComponent().lastPathComponent == "tmp",
      patches.allSatisfy(Self.isPatch)
    else { throw Problem("Invalid or copied session. Run stop, then start.") }
  }
  static func isPatch(_ name: String) -> Bool {
    name.hasSuffix(".dylib") && UUID(uuidString: String(name.dropLast(6))) != nil
  }
  // An interrupted delivery or install can leave the target ahead of our baseline.
  // Persist this uncertainty until the replacement is acknowledged and saved.
  func invalidate() throws {
    var prior = self
    prior.requiresRebuild = true
    try prior.save()
  }
  func save() throws { try JSONEncoder().encode(self).write(to: stateFile, options: .atomic) }
  static func clean(_ session: Session?) throws -> ResultMap {
    session?.retire()
    let names: Set<String> = [
      "session.json", "events.jsonl", "build.log", "pending.log", "overlay",
      "PatchModuleCache.noindex", baseline.lastPathComponent,
      pendingBaseline.lastPathComponent,
    ]
    for file in try fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
    where names.contains(file.lastPathComponent) || isPatch(file.lastPathComponent) {
      try fm.removeItem(at: file)
    }
    return ["ok": true, "stopped": true]
  }
  func retire() {
    guard UUID(uuidString: id) != nil, inbox.lastPathComponent == "ios-reloaded-" + id,
      inbox.deletingLastPathComponent().lastPathComponent == "tmp"
    else { return }
    var target = inbox
    // An external install can move the entire data container. Only retire
    // the original session in the configured app, never scan sibling inboxes.
    if !fm.fileExists(atPath: target.path), let simulator, let bundle,
      let path = try? sim(["get_app_container", simulator, bundle, "data"]),
      path.hasPrefix("/"), !path.contains("\n")
    {
      target = URL(fileURLWithPath: path).appendingPathComponent("tmp/ios-reloaded-" + id)
    }
    guard matchesInbox(target) else { return }
    try? Data().write(to: target.appendingPathComponent("disabled"), options: .atomic)
    try? fm.removeItem(at: target)
  }
  func verifiedBytes(_ file: URL) throws -> (Data, String) {
    let data = try Data(contentsOf: file)
    let digest = hex(SHA256.hash(data: data))
    guard digests?[file.lastPathComponent] == digest else {
      throw Problem("Cached patch changed. Rebuild required.")
    }
    return (data, digest)
  }
  func deliver(_ file: URL) throws {
    let key = UUID().uuidString
    let (data, digest) = try verifiedBytes(file)
    let payload = inbox.appendingPathComponent(key + ".dylib")
    let receiptFile = inbox.appendingPathComponent(key + ".json")
    defer {
      try? fm.removeItem(at: payload)
      try? fm.removeItem(at: receiptFile)
    }
    let request = ["id": key, "sha256": digest, "mac": sign(token, id, key, digest)]
    try data.write(to: payload, options: .withoutOverwriting)
    try json(request).write(to: inbox.appendingPathComponent("request.json"), options: .atomic)
    let receipt = try waitFor(receiptFile)
    guard receipt["id"] as? String == key, receipt["ok"] as? Bool == true else {
      throw Problem(receipt["message"] as? String ?? "Rejected patch.")
    }
  }
}

extension Config {
  // Swift String equality folds canonical equivalents. Source edits can
  // intentionally change a literal's UTF-8 bytes while retaining that equality.
  static func changedInputs(_ a: [String: String], _ b: [String: String]) -> [String] {
    Set(a.keys).union(b.keys).filter { path in
      guard let lhs = a[path], let rhs = b[path] else { return true }
      return !lhs.utf8.elementsEqual(rhs.utf8)
    }.sorted()
  }
  var fingerprint: String {
    get throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      let developer = try run(["/usr/bin/xcrun", "-f", "swiftc"])
      let stamp = try fm.attributesOfItem(atPath: developer)[.modificationDate] as? Date
      return hex(
        SHA256.hash(
          data: try encoder.encode(self)
            + Data("\(developer)\(stamp?.timeIntervalSince1970 ?? 0)".utf8)))
    }
  }
  func checkHotProduct(_ app: URL) throws {
    let infoData = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
    guard
      let info = try PropertyListSerialization.propertyList(from: infoData, format: nil)
        as? ResultMap,
      info["CFBundleIdentifier"] as? String == bundle,
      let executable = info["CFBundleExecutable"] as? String,
      !executable.isEmpty, !executable.contains("/")
    else { throw Problem("Unexpected build product.") }
    let images = [executable, executable + ".debug.dylib"].map { app.appendingPathComponent($0) }
      .filter { fm.fileExists(atPath: $0.path) }
    let hot = images.contains { image in
      guard let symbols = try? run(["/usr/bin/xcrun", "nm", "-gU", image.path]) else {
        return false
      }
      return symbols.split(whereSeparator: \.isNewline).contains { line in
        line.split(whereSeparator: \.isWhitespace).last == "_ios_reloaded_hot_marker"
      }
    }
    guard hot else { throw Problem("Missing hot Debug Simulator marker. Refusing to inject.") }
  }
  // Validate outside the replay fallback. An unrelated install must not trigger
  // an implicit rebuild that overwrites it.
  func installedProduct(previous: Session? = nil) throws -> String {
    let app = try sim(["get_app_container", simulator, bundle, "app"])
    guard app.hasPrefix("/"), app.hasSuffix(".app"), !app.contains("\n"),
      previous == nil || previous?.installedApp == app
    else { throw Problem("Installed application changed.") }
    // Never inject a replacement install (ordinary Debug, Release or Preview).
    try checkHotProduct(URL(fileURLWithPath: app))
    return app
  }
  func launch(_ files: [String: String], app: String, previous: Session? = nil) throws -> Session {
    let replay = previous?.patches ?? []
    let id = UUID().uuidString
    let token = hex(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) })
    let loaderPath = URL(fileURLWithPath: loader).standardizedFileURL.path
    let container = try sim(["get_app_container", simulator, bundle, "data"])
    guard container.hasPrefix("/"), !container.contains("\n") else {
      throw Problem("Invalid app container.")
    }
    let directory = URL(fileURLWithPath: container).appendingPathComponent("tmp/ios-reloaded-" + id)
    var committed = false
    defer {
      if !committed { try? fm.removeItem(at: directory) }
    }
    let output = try sim(
      ["launch", "--terminate-running-process", simulator, bundle],
      [
        "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": loaderPath,
        "SIMCTL_CHILD_IOS_RELOADED_SESSION": id,
        "SIMCTL_CHILD_IOS_RELOADED_TOKEN": token,
      ])
    let ready = try waitFor(directory.appendingPathComponent("ready.json"))
    guard ready["session"] as? String == id, let pid = ready["pid"] as? Int32, pid > 1,
      output.split(separator: "\n").contains(where: { $0 == "\(bundle): \(pid)" })
    else { throw Problem("Simulator loader identity mismatch.") }
    let session = Session(
      id: id, token: token, directory: directory.path, fingerprint: try fingerprint, pid: pid,
      applied: files, patches: replay, simulator: simulator, owner: root.path,
      installedApp: app, digests: previous?.digests ?? [:],
      frozen: fm.fileExists(atPath: baseline.path), bundle: bundle)
    do {
      for name in replay { try session.deliver(home.appendingPathComponent(name)) }
      try session.save()
      committed = true
    } catch {
      session.retire()
      throw error
    }
    return session
  }
  func restore() -> ResultMap {
    guard let route else { return [:] }
    do {
      _ = try sim(["openurl", simulator, route])
      return ["routeRequested": true]
    } catch { return ["routeRequested": false, "routeError": error.localizedDescription] }
  }
  func rebuild(_ reason: String, replacing previous: Session? = nil) throws -> ResultMap {
    if let previous { _ = try installedProduct(previous: previous) }
    let files = try snapshot()
    let loaderURL = URL(fileURLWithPath: loader)
    guard fm.isReadableFile(atPath: loaderURL.path) else {
      throw Problem("Build the loader first: \(loader)")
    }
    let pending = home.appendingPathComponent("pending.log")
    defer { try? fm.removeItem(at: pending) }
    let app: URL
    var viewCount: Int?
    var entry: String?
    if let automatic {
      let built = try automatic.build(self, files: files, log: pending)
      app = built.app
      viewCount = built.views
      entry = built.entry
    } else {
      let text = try run(build, extra: ["SIMULATOR_UDID": simulator], log: pending)
      guard
        let line = text.split(separator: "\n").last(where: { $0.hasPrefix("IOS_RELOADED_APP=") })
      else { throw Problem("Build must print IOS_RELOADED_APP=/absolute/path/App.app") }
      let product = String(line.dropFirst("IOS_RELOADED_APP=".count))
      guard product.hasPrefix("/"), product.hasSuffix(".app") else {
        throw Problem("Expected an absolute .app path.")
      }
      app = URL(fileURLWithPath: product)
      try checkHotProduct(app)
    }
    guard try Self.changedInputs(files, snapshot()).isEmpty else {
      throw Problem("Inputs changed while building. Retry.")
    }
    try? fm.removeItem(at: pendingBaseline)
    defer { try? fm.removeItem(at: pendingBaseline) }
    var warning: String?
    do {
      guard let original = entry ?? files.keys.sorted().first(where: isPatchSource) else {
        throw Problem("No eligible app Swift sources.")
      }
      try PatchCompiler.freeze(
        log: pending.path, original: original, module: module,
        output: pendingBaseline.path)
    } catch {
      warning = "Rebuild-only session: " + error.localizedDescription
    }
    // Xcode may have replaced the app while the fallback build was running.
    // Leave that install and the session alone until an explicit start.
    if let previous { _ = try installedProduct(previous: previous) }
    let old = try? Session.read()
    try old?.invalidate()
    // Reinstallation may relocate the data container, carrying its tmp
    // directory forward. Retire the inbox while the old path still exists.
    old?.retire()
    _ = try sim(["install", simulator, app.path])
    if fm.fileExists(atPath: baseline.path) { try fm.removeItem(at: baseline) }
    if warning == nil { try fm.moveItem(at: pendingBaseline, to: baseline) }
    for file in (try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
    where Session.isPatch(file.lastPathComponent) { try? fm.removeItem(at: file) }
    let session = try launch(files, app: installedProduct())
    var result: ResultMap = [
      "ok": true, "tier": "rebuilt", "reason": reason, "pid": session.pid,
      "patchable": warning == nil,
    ]
    if let viewCount { result["instrumentedBodies"] = viewCount }
    if let warning { result["warning"] = warning }
    return result.merging(restore()) { a, _ in a }
  }
  func apply(_ current: Session, dryRun: Bool = false) throws -> ResultMap {
    func fallback(_ reason: String) throws -> ResultMap {
      if dryRun { return ["ok": false, "tier": "wouldRebuild", "reason": reason, "loaded": false] }
      return try rebuild(reason, replacing: current)
    }
    var session = current
    if session.requiresRebuild == true {
      return try fallback("Previous install or patch was interrupted.")
    }
    let now = try snapshot()
    let changes = Self.changedInputs(now, session.applied)
    let live = session.live
    if changes.isEmpty && (live || dryRun) {
      return ["ok": true, "tier": "unchanged", "reason": "No changed inputs."]
    }
    var artifact: URL?
    var committed = false
    defer {
      if let artifact, !committed { try? fm.removeItem(at: artifact) }
    }
    if !changes.isEmpty {
      guard changes.count == 1, let path = changes.first, isPatchSource(path),
        let before = session.applied[path], let after = now[path]
      else { return try fallback("Multiple, new, deleted or watched inputs.") }
      let source: String
      do {
        source = try Transformer.patch(
          before: automatic == nil ? before : Transformer.observe(before).text,
          after: automatic == nil ? after : Transformer.observe(after).text, module: module,
          filename: URL(fileURLWithPath: path).lastPathComponent)
      } catch TransformerError.unsupported(let reason) { return try fallback(reason) }
      guard session.frozen == true else { return try fallback("No frozen compiler baseline.") }
      let file = home.appendingPathComponent(UUID().uuidString + ".dylib")
      do {
        try PatchCompiler.compile(
          source: source, log: baseline.path, original: path, output: file.path)
      } catch let error as PatchCompiler.Failure {
        return try fallback(
          "Patch \(error.stage.rawValue) failed: \(error.description.prefix(400))")
      }
      artifact = file
      guard try Self.changedInputs(now, snapshot()).isEmpty else {
        throw Problem("Inputs changed while compiling. Retry.")
      }
      if dryRun { return ["ok": true, "tier": "compiled", "changed": changes, "loaded": false] }
      if live { try session.invalidate() }
      session.patches.append(file.lastPathComponent)
      var hashes = session.digests ?? [:]
      hashes[file.lastPathComponent] = hex(SHA256.hash(data: try Data(contentsOf: file)))
      session.digests = hashes
    }
    if live, let artifact {
      do {
        try session.deliver(artifact)
        session.applied = now
        try session.save()
        committed = true
        return [
          "ok": true, "tier": "patched", "reason": "Loader acknowledged replacement.",
          "changed": changes, "pid": session.pid,
        ]
      } catch { return try fallback("Patch not acknowledged: \(error.localizedDescription)") }
    }
    // A parallel normal install may also have occurred during compilation.
    let app = try installedProduct(previous: session)
    do {
      let next = try launch(now, app: app, previous: session)
      committed = true
      session.retire()
      return [
        "ok": true, "tier": "relaunched", "reason": "Previous process exited. Replayed patches.",
        "pid": next.pid,
      ].merging(restore()) { a, _ in a }
    } catch { return try fallback("Replay failed: \(error.localizedDescription)") }
  }
}
