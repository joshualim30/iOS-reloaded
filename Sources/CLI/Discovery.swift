import Foundation

// Keep automatic sessions outside the consumer's checkout. The Darwin directory
// is stable across CLI and GUI clients even when they supply different TMPDIRs.
let automaticHome: URL = {
  var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
  let size = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
  let base = size > 0 && size <= buffer.count ? String(cString: buffer) : NSTemporaryDirectory()
  return URL(fileURLWithPath: base).appendingPathComponent(
    "ios-reloaded-\(getuid())-\(digest(root.path))")
}()
let templateFile = root.appendingPathComponent("reload.json")
let automaticFile = automaticHome.appendingPathComponent("setup.json")

struct XcodeApp: Codable {
  let project, scheme, product: String
  var target, wrapper: String?

  // Preserve the wrapper chosen by setup across CLI and MCP processes.
  static var builder: String? { env["IOS_RELOADED_XCODEBUILD"] }
  static func tool(_ wrapper: String?) throws -> [String] {
    guard let wrapper else { return ["/usr/bin/xcrun", "xcodebuild"] }
    guard wrapper.hasPrefix("/"), fm.isExecutableFile(atPath: wrapper) else {
      throw Problem("IOS_RELOADED_XCODEBUILD must be an absolute path to an executable.")
    }
    return [wrapper]
  }

  static let listOptions = ["-disableAutomaticPackageResolution", "-skipPackageUpdates"]
  static func command(_ project: String, wrapper: String? = builder) throws -> [String] {
    try tool(wrapper) + [
      project.hasSuffix(".xcworkspace") ? "-workspace" : "-project",
      project,
    ] + listOptions
  }
  static func arguments(
    _ project: String, _ scheme: String, _ simulator: String,
    wrapper: String? = builder
  ) throws -> [String] {
    try command(project, wrapper: wrapper) + [
      "-configuration", "Debug", "-scheme", scheme, "-destination",
      "platform=iOS Simulator,id=" + simulator, "ONLY_ACTIVE_ARCH=YES",
    ]
  }

  static func containers(in base: URL = root) throws -> [String] {
    var paths = [String]()
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
    func visit(_ folder: URL, _ depth: Int) throws {
      for item in try fm.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
      {
        let attrs = try item.resourceValues(forKeys: keys)
        guard attrs.isDirectory == true, attrs.isSymbolicLink != true,
          !["Pods", "Carthage", "DerivedData", "build", "node_modules", "vendor", "SourcePackages"]
            .contains(item.lastPathComponent)
        else { continue }
        if ["xcodeproj", "xcworkspace"].contains(item.pathExtension) {
          paths.append(item.pathComponents.suffix(depth + 1).joined(separator: "/"))
        } else if depth < 4
          && !["app", "framework", "xcassets", "xcarchive", "bundle", "xcframework"].contains(
            item.pathExtension)
        {
          try visit(item, depth + 1)
        }
      }
    }
    try visit(base, 0)
    return paths.sorted()
  }

  static func schemes(_ project: String) throws -> [String] {
    let text = try run(command(project) + ["-list", "-json"], stdoutOnly: true)
    let result = try JSONDecoder().decode([String: Listing].self, from: Data(text.utf8))
    return (result["project"] ?? result["workspace"])?.schemes ?? []
  }
  private struct Listing: Decodable { var schemes: [String]? }

  static func devices() throws -> [[String: String]] {
    let output = try sim(["list", "devices", "booted", "--json"])
    struct Device: Decodable { var name, udid, state: String }
    struct List: Decodable { var devices: [String: [Device]] }
    let list = try JSONDecoder().decode(List.self, from: Data(output.utf8))
    return list.devices.filter { $0.key.contains(".iOS-") }.flatMap { $0.value }
      .filter { $0.state == "Booted" }.map { ["name": $0.name, "udid": $0.udid] }
      .sorted { $0["udid"]! < $1["udid"]! }
  }

  static func discover() throws -> ResultMap {
    let paths = try containers()
    let projects: [ResultMap] = paths.map { path in
      do { return ["path": path, "schemes": try schemes(path)] } catch {
        return ["path": path, "error": error.localizedDescription]
      }
    }
    return ["ok": true, "containers": projects, "bootedSimulators": try devices()]
  }

  static func select(_ requested: String?, _ choices: [String], _ kind: String) throws -> String {
    if let requested, choices.contains(requested) { return requested }
    if requested == nil, choices.count == 1 { return choices[0] }
    throw Problem("Choose one \(kind) from discover. Available: \(choices.joined(separator: ", "))")
  }

  static func settings(_ arguments: [String]) throws -> [String: String] {
    let text = try run(arguments + ["-showBuildSettings", "-json"], stdoutOnly: true)
    return try appSettings(Data(text.utf8))
  }

  static func appSettings(_ data: Data) throws -> [String: String] {
    struct Target: Decodable { let buildSettings: [String: String] }
    let apps = try JSONDecoder().decode([Target].self, from: data).map(\.buildSettings).filter {
      $0["PRODUCT_TYPE"] == "com.apple.product-type.application"
        && $0["PLATFORM_NAME"] == "iphonesimulator"
    }
    guard apps.count == 1, let s = apps.first, s["CONFIGURATION"] == "Debug",
      s["SWIFT_OPTIMIZATION_LEVEL"] == "-Onone",
      s["SWIFT_ACTIVE_COMPILATION_CONDITIONS"]?.split(separator: " ").contains("DEBUG") == true,
      let deployment = s["IPHONEOS_DEPLOYMENT_TARGET"], (Double(deployment) ?? 0) >= 17
    else {
      throw Problem(
        "Select a scheme with one iOS Simulator app, iOS 17+, Debug, DEBUG and -Onone.")
    }
    return s
  }

  static func setup(_ options: [String: String], loader: String) throws -> ResultMap {
    guard !fm.fileExists(atPath: templateFile.path) else {
      throw Problem("Existing reload.json takes precedence. Use start.")
    }
    try privateDir(automaticHome)
    return try locked(automaticHome.appendingPathComponent("lock")) {
      guard !fm.fileExists(atPath: stateFile.path) else {
        throw Problem("Stop the existing session before setup.")
      }
      let project = try select(options["project"], containers(), "project")
      let scoped = try requiresScope(project)
      let scheme = try select(options["scheme"], schemes(project), "scheme")
      let id = try select(
        options["simulator"]?.uppercased(), devices().compactMap { $0["udid"] },
        "booted iOS simulator")
      let s = try settings(arguments(project, scheme, id))
      guard let target = s["TARGET_NAME"], !target.isEmpty,
        let module = s["PRODUCT_MODULE_NAME"], let bundle = s["PRODUCT_BUNDLE_IDENTIFIER"],
        let rawRoot = s["SRCROOT"], let dir = s["TARGET_BUILD_DIR"],
        let app = s["FULL_PRODUCT_NAME"],
        app.hasSuffix(".app")
      else {
        throw Problem("Missing Xcode app product settings.")
      }
      let src = URL(fileURLWithPath: rawRoot).resolvingSymlinksInPath().path
      let checkout = root.resolvingSymlinksInPath().path
      guard src == checkout || src.hasPrefix(checkout + "/") else {
        throw Problem("The Xcode source root must be inside this checkout.")
      }
      let auto = Self(
        project: project, scheme: scheme, product: dir + "/" + app,
        target: target, wrapper: builder)
      var watch = [try projectFile(project)]
      for base in Set([src, checkout]).sorted() {
        let packages = base + "/Packages"
        guard src != packages, !src.hasPrefix(packages + "/") else { continue }
        if (try? fm.attributesOfItem(atPath: packages)[.type] as? FileAttributeType)
          == .typeDirectory
        {
          watch.append(packages)
        }
      }
      if let info = s["INFOPLIST_FILE"], !info.isEmpty {
        watch.append(
          URL(fileURLWithPath: info, relativeTo: URL(fileURLWithPath: src, isDirectory: true)).path)
      }
      let cfg = Config(
        module: module, bundle: bundle, simulator: id, loader: loader, sources: [src],
        build: [], watch: watch, automatic: auto)
      try JSONEncoder().encode(cfg).write(to: automaticFile, options: .atomic)
      return [
        "ok": true, "project": project, "scheme": scheme, "bundle": bundle, "module": module,
        "simulator": id, "loader": loader, "mode": "automatic", "target": target,
        "product": auto.product, "requiresSourceList": scoped,
      ]
    }
  }
}
