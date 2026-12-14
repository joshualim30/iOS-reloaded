import CryptoKit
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

  func build(_ cfg: Config, files: [String: String], log: URL) throws -> (
    app: URL, views: Int, entry: String
  ) {
    try Self.validateProject(project)
    let dir = home.appendingPathComponent("overlay")
    try privateDir(dir)
    defer { try? fm.removeItem(at: dir) }
    var roots = [[String: String]]()
    var views = 0
    var entries = [String]()
    for path in files.keys.sorted() where cfg.isPatchSource(path) {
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
      // Foundation enumeration can return /private/var where Xcode uses /var.
      let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      for spelling in Set([path, canonical]).sorted() {
        roots.append(["type": "file", "name": spelling, "external-contents": destination.path])
      }
    }
    guard entries.count == 1 && views > 0 else {
      throw Problem(
        "Expected one @main SwiftUI App and a supported SwiftUI View. Use a wrapper for other targets."
      )
    }
    let map = dir.appendingPathComponent("map.json")
    try JSONSerialization.data(
      withJSONObject: ["version": 0, "use-external-names": false, "roots": roots],
      options: .sortedKeys
    ).write(to: map)
    // Xcode's caching driver can consume bare -vfsoverlay without forwarding it.
    // Include the generator version in the command to invalidate older jobs.
    let flags =
      "$(inherited) -DHOT_RELOAD -DIOS_RELOADED_V1 -Xfrontend -enable-implicit-dynamic -Xfrontend -enable-private-imports -v -Xfrontend -vfsoverlay -Xfrontend \"\(map.path)\""
    let arguments = Self.arguments(project, scheme, cfg.simulator) + [
      "OTHER_SWIFT_FLAGS=" + flags, "DEFINES_MODULE=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
      "COMPILATION_CACHE_ENABLE_CACHING=YES",
    ]
    // A previous marked app can still exist after Xcode changes output directories.
    let settings = try Self.settings(arguments)
    guard settings["PRODUCT_MODULE_NAME"] == cfg.module,
      settings["PRODUCT_BUNDLE_IDENTIFIER"] == cfg.bundle,
      let dir = settings["TARGET_BUILD_DIR"], let name = settings["FULL_PRODUCT_NAME"],
      dir + "/" + name == product
    else { throw Problem("Xcode product settings changed. Run stop, then setup and start.") }
    let output = try run(arguments + ["build"], log: log)
    let app = URL(fileURLWithPath: product)
    try cfg.checkHotProduct(app)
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
    }
    return (app, views, entries[0])
  }
}
