import Bridge
import Foundation

umask(0o077)
let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"
let serverRevision = command == "mcp" ? UpdateInstall.runningPrefix.flatMap(UpdateInstall.revision) : nil

// Each stdio process has an identity. A CLI caller opts in explicitly.
let agent =
  env["IOS_RELOADED_AGENT"].flatMap { $0.isEmpty ? nil : $0 }
  ?? (command == "mcp" ? UUID().uuidString : nil)

func dispatch(_ operation: String, _ options: [String: String]) -> ResultMap {
  let start = Date()
  func execute() throws -> ResultMap {
    if let serverRevision, serverRevision != UpdateInstall.runningPrefix.flatMap(UpdateInstall.revision) {
      throw Problem("Restart the MCP server to use the updated CLI.")
    }
    if ["channel", "subscribe", "check_update", "update"].contains(operation) {
      return try Updates().execute(operation, channel: options["channel"])
    }
    if operation == "doctor" {
      let toolchain = try Compatibility.current()
      let sdk = try run(["/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"])
      let available = (try? sim(["list", "devices", "booted"])) != nil
      return [
        "ok": available && toolchain.enabled && !disabled(),
        "xcode": toolchain.xcode, "compiler": toolchain.swift,
        "testedToolchain": toolchain.tested,
        "compatibleToolchain": toolchain.compatible,
        "guidance": toolchain.guidance, "sdk": sdk,
        "simulatorService": available,
        "disabled": disabled(),
      ]
    }
    if operation == "discover" { return try XcodeApp.discover() }
    guard !disabled() || ["stop", "release", "status", "logs"].contains(operation) else {
      throw Problem("Hot reload disabled.")
    }
    if operation == "probe" && command == "probe" && args.count > 1 {
      return try probe(Array(args.dropFirst()))
    }
    if operation == "init" || operation == "setup" {
      let assets = Bundle.main.executableURL?.resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("share/ios-reloaded")
      let installed = assets.map { $0.appendingPathComponent("Loader.dylib").path }
        .flatMap { fm.isReadableFile(atPath: $0) ? $0 : nil }
      if operation == "setup" {
        var candidates = [installed].compactMap { $0 }
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath()
          .deletingLastPathComponent()
        while let current = folder, current.path != "/" {
          if current.lastPathComponent == ".build" {
            candidates.append(current.appendingPathComponent("Loader.dylib").path)
            break
          }
          folder = current.deletingLastPathComponent()
        }
        guard let loader = candidates.first(where: fm.isReadableFile(atPath:)) else {
          throw Problem("Install the CLI and loader together, or run ./verify first.")
        }
        return try XcodeApp.setup(options, loader: loader)
      }
      guard let simulator = options["simulator"], UUID(uuidString: simulator) != nil else {
        throw Problem("init requires simulator UDID.")
      }
      guard !fm.fileExists(atPath: automaticHome.appendingPathComponent("session.json").path) else {
        throw Problem("Stop the automatic session before writing a manual configuration.")
      }
      let demo = "Fixtures/Demo/Demo.xcodeproj"
      let projectFile =
        fm.fileExists(atPath: demo)
        ? try XcodeApp.projectFile(demo) : demo + "/project.pbxproj"
      let config = Config(
        module: "Demo", bundle: "dev.iosreloaded.Demo", simulator: simulator,
        loader: installed ?? ".build/Loader.dylib", sources: ["Fixtures/Demo/App"],
        build: ["./Fixtures/build.sh", "hot"], route: nil,
        watch: [
          "Integration/ReloadHook.swift", projectFile,
          "Fixtures/Demo/Info.plist",
        ])
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try encoder.encode(config).write(
        to: root.appendingPathComponent("reload.json"), options: .withoutOverwriting)
      var result: ResultMap = ["ok": true, "configuration": "reload.json", "loader": config.loader]
      if installed != nil, let assets {
        result["hook"] = assets.appendingPathComponent("ReloadHook.swift").path
      }
      return result
    }
    try privateDir(home)
    return try locked(home.appendingPathComponent("lock"), wait: operation != "acquire") {
      if operation == "logs" {
        let data = (try? String(contentsOf: logFile)) ?? ""
        return [
          "ok": true,
          "events": data.split(separator: "\n").suffix(30).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8))
          },
        ]
      }
      let session = try? Session.read()
      if operation == "status" {
        var result: ResultMap = [
          "ok": true, "active": session?.live ?? false, "disabled": disabled(),
          "patches": session?.patches.count ?? 0,
          "requiresRebuild": session?.requiresRebuild ?? false,
          "patchable": session?.frozen == true && session?.requiresRebuild != true,
        ]
        if let session, result["active"] as? Bool == true { result["pid"] = session.pid }
        if let id = session?.simulator ?? (try? Config.read())?.simulator {
          result["simulator"] = id
          let lease = try SimulatorLease(simulator: id)
          do { result.merge(try lease.status(agent: agent)) { _, new in new } } catch is Busy {
            result["reservation"] = "busy"
          }
        }
        return result
      }
      if operation == "probe" {
        let cfg = try Config.read()
        guard let session, try session.fingerprint == cfg.fingerprint,
          try Compatibility.current(builder: cfg.automatic?.wrapper ?? XcodeApp.builder).enabled
        else {
          throw Problem("Start a compatible hot session first.")
        }
        return try cfg.apply(session, dryRun: true)
      }
      guard let action = SimulatorLease.Action(rawValue: operation) else {
        throw Problem("Unknown command. See help.")
      }
      if action == .stop || action == .release {
        guard let id = session?.simulator ?? (try? Config.read())?.simulator else {
          guard action == .stop else { throw Problem("No configured simulator.") }
          return try Session.clean(session)
        }
        return try SimulatorLease(simulator: id).perform(action, agent: agent) {
          try Session.clean(session)
        }
      }
      let cfg = try Config.read()
      let lease = try SimulatorLease(simulator: cfg.simulator)
      if fm.fileExists(atPath: stateFile.path) {
        guard let session, try session.fingerprint == cfg.fingerprint else {
          throw Problem("Invalid session or configuration changed. Run stop first.")
        }
      }
      var result: ResultMap
      do {
        result = try lease.perform(action, agent: agent) {
          guard
            try Compatibility.current(builder: cfg.automatic?.wrapper ?? XcodeApp.builder).enabled
          else { throw Problem(Compatibility.guidance) }
          if action == .apply {
            guard let session else { throw Problem("No session. Run start or acquire first.") }
            return try cfg.apply(session)
          }
          return try cfg.rebuild("Requested hot baseline.")
        }
      } catch let error as Busy { throw error } catch {
        result = ["ok": false, "tier": "failed", "reason": error.localizedDescription]
      }
      result["durationMs"] = Int(Date().timeIntervalSince(start) * 1000)
      var entry = result
      entry["at"] = ISO8601DateFormatter().string(from: Date())
      let previous = (try? String(contentsOf: logFile)) ?? ""
      var data = Data(
        previous.split(separator: "\n").suffix(99).map { String($0) + "\n" }.joined().utf8)
      data.append(json(entry))
      data.append(10)
      try? data.write(to: logFile, options: .atomic)
      return result
    }
  }
  do { return try execute() } catch is Busy {
    return ["ok": false, "tier": "busy", "retryable": true, "reason": Busy().localizedDescription]
  } catch {
    return ["ok": false, "tier": "failed", "reason": error.localizedDescription]
  }
}

switch command {
case "mcp": Bridge.run(handler: dispatch)
case "help", "--help", "-h":
  print(
    """
    ios-reloaded • iOS Simulator hot reload
      doctor                            Check local toolchain and CoreSimulator
      channel                           Show update channel and installed revision
      subscribe release|beta|dev        Select production, staging or development
      update --check                    Check the subscribed branch without installing
      update                            Build and install from the subscribed branch
      discover                          List projects, schemes and booted iOS simulators
      setup [UDID [PROJECT [SCHEME]]]   Automatic SwiftUI hot build configuration
      init SIMULATOR_UDID               Write example reload.json (never overwrite)
      start | apply | status | logs | stop
      acquire | release                 Agent turn (set IOS_RELOADED_AGENT)
      mcp                               Run stdio server in configured worktree
      probe                             Compile pending edits without loading them
      probe MODULE ORIGINAL EDITED LOG OUTPUT
    """)
default:
  let operation = args == ["update", "--check"] ? "check_update" : command
  let keys: [String] = switch operation {
  case "setup": ["simulator", "project", "scheme"]
  case "init": ["simulator"]
  case "subscribe": ["channel"]
  default: []
  }
  let values = args.dropFirst(operation == "check_update" && command == "update" ? 2 : 1)
  if values.count > keys.count && command != "probe" {
    print(#"{"ok":false,"reason":"Unexpected arguments. See help."}"#)
    exit(1)
  }
  let result = dispatch(operation, Dictionary(uniqueKeysWithValues: zip(keys, values)))
  print(String(decoding: json(result), as: UTF8.self))
  if result["ok"] as? Bool != true { exit(1) }
}
