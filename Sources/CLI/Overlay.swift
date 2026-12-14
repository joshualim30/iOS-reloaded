import CryptoKit
import Engine
import Foundation
import Transformer

extension XcodeApp {
  private static let runtime = """

    #if DEBUG && HOT_RELOAD && os(iOS) && targetEnvironment(simulator)
    import Foundation
    import Observation
    @_cdecl("ios_reloaded_hot_marker") public func __iosReloadedMarker() {}
    @MainActor @Observable final class __IOSReloadTick {
      static let shared = __IOSReloadTick()
      var value = 0
      private init() {
        _ = NotificationCenter.default.addObserver(
          forName: Notification.Name("ios-reloaded.didApply"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.value &+= 1 } }
      }
    }
    #endif

    """

  // Xcode expands a nested setting separately for each target in the scheme.
  // Keep the flags together so a dependency cannot get just the overlay or
  // just the dynamic dispatch options. Undefined keys expand to nothing.
  private func hotFlags(_ module: String, map: URL, refresh: Bool = false) throws -> [String] {
    guard let target, !target.isEmpty, module.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil
    else { throw Problem("Expected an app target and Swift module. Run setup again.") }
    func identifier(_ name: String) -> String {
      name.replacing(#/[^A-Za-z0-9_]/#, with: "_")
    }
    let name = URL(fileURLWithPath: project).deletingPathExtension().lastPathComponent
    let key =
      "IOS_RELOADED_\(identifier(name))_\(identifier(target))_\(module)_com_apple_product_type_application_iphonesimulator"
    let lookup =
      "$(IOS_RELOADED_$(PROJECT_NAME:identifier)_$(TARGET_NAME:identifier)_$(PRODUCT_MODULE_NAME)_$(PRODUCT_TYPE:identifier)_$(PLATFORM_NAME))"
    let nonce =
      refresh
      ? " -DIOS_RELOADED_REFRESH_" + UUID().uuidString.replacingOccurrences(of: "-", with: "") : ""
    // Pass the overlay to the frontend explicitly, including with caching enabled.
    return [
      key
        + "=-DHOT_RELOAD -DIOS_RELOADED_V1 -Xfrontend -enable-implicit-dynamic -Xfrontend -enable-private-imports -v -Xfrontend -vfsoverlay -Xfrontend \"\(map.path)\""
        + nonce,
      "OTHER_SWIFT_FLAGS=$(inherited) " + lookup,
    ]
  }

  // A folder name is not target membership. Ask the normal scheme build for
  // the app's actual compile inputs, including synchronized-group exclusions.
  // A fresh hot build below checks the list again before any install.
  private struct Membership: Codable {
    let key: String
    let sources: Set<String>
  }
  private func membership(
    _ cfg: Config, files: [String: String], list: URL,
    arguments: [String]
  ) throws -> Membership {
    let cache = home.appendingPathComponent("membership.json")
    let inputs = files.keys.sorted().map { path in
      path.hasSuffix(".swift") ? path : path + ":" + files[path]!
    }
    let key = try digest(cfg.fingerprint + list.path + inputs.joined(separator: "\0"))
    if let data = try? Data(contentsOf: cache),
      let saved = try? JSONDecoder().decode(Membership.self, from: data), saved.key == key
    {
      return saved
    }
    try run(arguments + ["build"])
    let members = try PatchCompiler.sourcePaths(in: list)
    return Membership(key: key, sources: members)
  }

  func build(_ cfg: Config, files: [String: String], log: URL) throws -> (
    app: URL, views: Int, entry: String
  ) {
    let scoped = try Self.requiresScope(project)
    let dir = home.appendingPathComponent("overlay")
    try privateDir(dir)
    defer { try? fm.removeItem(at: dir) }
    let map = dir.appendingPathComponent("map.json")
    let base =
      try Self.arguments(project, scheme, cfg.simulator, wrapper: wrapper ?? Self.builder)
      + ["COMPILER_INDEX_STORE_ENABLE=NO", "COMPILATION_CACHE_ENABLE_CACHING=YES"]
    var flags = try hotFlags(cfg.module, map: map)
    let settings = try Self.settings(base + flags)
    guard settings["TARGET_NAME"] == target, settings["PRODUCT_MODULE_NAME"] == cfg.module,
      settings["PRODUCT_BUNDLE_IDENTIFIER"] == cfg.bundle,
      let buildDir = settings["TARGET_BUILD_DIR"], let name = settings["FULL_PRODUCT_NAME"],
      buildDir + "/" + name == product
    else { throw Problem("Xcode product settings changed. Run stop, then setup and start.") }
    guard settings["OTHER_SWIFT_FLAGS"]?.contains("-DIOS_RELOADED_V1") == true else {
      throw Problem("Xcode did not resolve hot flags for the selected app. Use a manual wrapper.")
    }
    var scope: (list: URL, members: Membership)?
    if scoped {
      guard let folder = settings["OBJECT_FILE_DIR_normal"], let arch = settings["ARCHS"],
        let productName = settings["PRODUCT_NAME"], !productName.isEmpty,
        !productName.contains("/"),
        ["arm64", "x86_64"].contains(arch)
      else { throw Problem("Expected one active simulator architecture and an object directory.") }
      // The file list uses PRODUCT_NAME even when PRODUCT_MODULE_NAME differs.
      let list = URL(fileURLWithPath: folder).appendingPathComponent(arch)
        .appendingPathComponent(productName + ".SwiftFileList")
      scope = (list, try membership(cfg, files: files, list: list, arguments: base))
    }
    var roots = [[String: String]]()
    var views = 0
    var entries = [String]()
    for path in files.keys.sorted() where path.hasSuffix(".swift") {
      // Foundation enumeration can return /private/var where Xcode uses /var.
      let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      guard scope?.members.sources.contains(canonical) != false, cfg.isPatchSource(path)
      else { continue }
      let source = files[path]!
      guard !source.contains("ios_reloaded_hot_marker") && !source.contains("@ObserveReload")
      else { throw Problem("Existing integration found. Use reload.json and your hot wrapper.") }
      let edit = Transformer.observe(source)
      guard edit.views > 0 || edit.entry else { continue }
      views += edit.views
      if edit.entry { entries.append(path) }
      let destination = dir.appendingPathComponent(digest(path) + ".swift")
      try (edit.text + (edit.entry ? Self.runtime : "")).write(
        to: destination, atomically: true, encoding: .utf8)
      for spelling in Set([path, canonical]).sorted() {
        roots.append(["type": "file", "name": spelling, "external-contents": destination.path])
      }
    }
    guard entries.count == 1 && views > 0 else {
      throw Problem(
        "Expected one @main SwiftUI App and a supported SwiftUI View. Use a wrapper for other targets."
      )
    }
    try JSONSerialization.data(
      withJSONObject: ["version": 0, "use-external-names": false, "roots": roots],
      options: .sortedKeys
    ).write(to: map)
    let app = URL(fileURLWithPath: product)
    for attempt in 0...1 {
      let output = try run(base + flags + ["build"], log: log)
      try cfg.checkHotProduct(app)
      if try saveDriver(cfg, app: app, output: output, log: log) { break }
      // A package-only relink can change the images but omit the app compiler
      // job. Request one fresh app compilation instead of trusting stale flags.
      if attempt == 0 { flags = try hotFlags(cfg.module, map: map, refresh: true) }
    }
    if let scope {
      let cache = home.appendingPathComponent("membership.json")
      guard try PatchCompiler.sourcePaths(in: scope.list) == scope.members.sources else {
        try? fm.removeItem(at: cache)
        throw Problem("App target sources changed during the build. Retry start.")
      }
      try JSONEncoder().encode(scope.members).write(to: cache, options: .atomic)
    }
    return (app, views, entries[0])
  }

  private func saveDriver(_ cfg: Config, app: URL, output: String, log: URL) throws -> Bool {
    // No-op Xcode builds can omit the driver command. Reuse only a job
    // belonging to the exact same built executable and debug image.
    let cache = home.appendingPathComponent("driver")
    let executable = try run([
      "/usr/bin/plutil", "-extract", "CFBundleExecutable", "raw", "-o", "-",
      app.appendingPathComponent("Info.plist").path,
    ])
    var hash = SHA256()
    hash.update(data: Data(try cfg.fingerprint.utf8))
    for name in [executable, executable + ".debug.dylib"] {
      let url = app.appendingPathComponent(name)
      if fm.fileExists(atPath: url.path) {
        hash.update(data: try Data(contentsOf: url, options: .mappedIfSafe))
      }
    }
    let key = hex(hash.finalize()) + "\n"
    let lines = output.split(separator: "\n").filter {
      $0.contains("builtin-SwiftDriver --") && $0.contains("-module-name " + cfg.module + " ")
    }
    if !lines.isEmpty {
      try (key + lines.joined(separator: "\n")).write(to: cache, atomically: true, encoding: .utf8)
    } else if let saved = try? String(contentsOf: cache), saved.hasPrefix(key) {
      try (output + "\n" + saved.dropFirst(key.count)).write(
        to: log, atomically: true, encoding: .utf8)
    } else {
      return false
    }
    return true
  }
}
