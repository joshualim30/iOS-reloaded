import CryptoKit
import Darwin
import Foundation

typealias ResultMap = [String: Any]
let fm = FileManager.default
let env = ProcessInfo.processInfo.environment
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
func digest(_ text: String) -> String { hex(SHA256.hash(data: Data(text.utf8))) }
var home: URL {
  fm.fileExists(atPath: templateFile.path)
    || fm.fileExists(atPath: root.appendingPathComponent(".ios-reloaded/session.json").path)
    ? root.appendingPathComponent(".ios-reloaded") : automaticHome
}
let machine = fm.homeDirectoryForCurrentUser.appendingPathComponent(".ios-reloaded")
var stateFile: URL { home.appendingPathComponent("session.json") }
var logFile: URL { home.appendingPathComponent("events.jsonl") }
var baseline: URL { home.appendingPathComponent("baseline") }
var pendingBaseline: URL { home.appendingPathComponent("pending-baseline") }
let disabled = {
  env["XCODE_RUNNING_FOR_PREVIEWS"] == "1" || env["IOS_RELOADED_DISABLE"] == "1"
    || fm.fileExists(atPath: machine.appendingPathComponent("disabled").path)
}

struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
  bytes.map { String(format: "%02x", $0) }.joined()
}
func sign(_ token: String, _ session: String, _ id: String, _ hash: String) -> String {
  hex(
    HMAC<SHA256>.authenticationCode(
      for: Data("\(session)\n\(id)\n\(hash)".utf8), using: SymmetricKey(data: Data(token.utf8))))
}
func json(_ obj: ResultMap) -> Data {
  (try? JSONSerialization.data(
    withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
}
func privateDir(_ url: URL) throws {
  try fm.createDirectory(
    at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let attrs = try fm.attributesOfItem(atPath: url.path)
  guard attrs[.type] as? FileAttributeType == .typeDirectory,
    attrs[.ownerAccountID] as? Int == Int(getuid()),
    (attrs[.posixPermissions] as? Int ?? 511) & 0o077 == 0
  else { throw Problem("Expected a private directory (0700): \(url.path)") }
}
func locked<T>(_ file: URL, wait: Bool = true, _ operation: () throws -> T) throws -> T {
  let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw Problem("Cannot open session lock.") }
  defer { close(fd) }
  guard flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
    if errno == EWOULDBLOCK { throw Busy() }
    throw Problem("Cannot acquire session lock.")
  }
  return try operation()
}
@discardableResult
func run(
  _ args: [String], extra: [String: String] = [:], log: URL? = nil,
  stdoutOnly: Bool = false, directory: URL? = nil, environment env: [String: String] = env
) throws -> String {
  guard let command = args.first else { throw Problem("Missing build command.") }
  let p = Process()
  if let directory { p.currentDirectoryURL = directory }
  let pipe = Pipe()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  p.arguments = args
  p.standardInput = FileHandle.nullDevice
  p.standardOutput = pipe
  // Keep warnings out of parsed values but include diagnostics on failure.
  // A second undrained pipe can deadlock verbose compilers.
  let errors = stdoutOnly ? tmpfile() : nil
  defer { if let errors { fclose(errors) } }
  if stdoutOnly {
    guard let errors else { throw Problem("Cannot capture command diagnostics.") }
    p.standardError = FileHandle(fileDescriptor: fileno(errors), closeOnDealloc: false)
  } else {
    p.standardError = pipe
  }
  p.environment = env.merging(extra) { _, new in new }
  try p.run()
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  if let log { try data.write(to: log, options: .atomic) }
  let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  guard p.terminationStatus == 0 else {
    var diagnostics = text
    if let errors {
      rewind(errors)
      let handle = FileHandle(fileDescriptor: fileno(errors), closeOnDealloc: false)
      diagnostics += "\n" + String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }
    throw Problem("\(command) failed. \(diagnosticSummary(diagnostics))")
  }
  return text
}
func sim(_ args: [String], _ extra: [String: String] = [:]) throws -> String {
  try run(["/usr/bin/xcrun", "simctl"] + args, extra: extra)
}
struct Config: Codable {
  var module, bundle, simulator, loader: String
  var sources, build: [String]
  var route: String?
  var watch: [String]?
  var automatic: XcodeApp?
  static func read() throws -> Config {
    let url = fm.fileExists(atPath: templateFile.path) ? templateFile : automaticFile
    guard fm.fileExists(atPath: url.path) else {
      throw Problem("Run setup or supply reload.json first.")
    }
    let c = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard UUID(uuidString: c.simulator) != nil, !c.build.isEmpty || c.automatic != nil,
      !c.sources.isEmpty,
      !c.bundle.isEmpty, !c.module.isEmpty
    else { throw Problem("Check reload.json and set a specific simulator UDID.") }
    return c
  }
  func isPatchSource(_ path: String) -> Bool {
    guard path.hasSuffix(".swift") else { return false }
    let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    func includes(_ name: String) -> Bool {
      let base = URL(fileURLWithPath: name, relativeTo: root).resolvingSymlinksInPath().path
      return canonical == base || canonical.hasPrefix(base + "/")
    }
    return sources.contains(where: includes) && !(watch ?? []).contains(where: includes)
  }
  func snapshot() throws -> [String: String] {
    var files = [String: String]()
    for name in sources + (watch ?? []) {
      let dir = URL(fileURLWithPath: name, relativeTo: root).resolvingSymlinksInPath()
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: dir.path, isDirectory: &isDir) else {
        throw Problem("Missing source: \(name)")
      }
      func add(_ file: URL) throws {
        if file.pathExtension == "swift" && watch?.contains(name) != true {
          files[file.path] = try String(contentsOf: file, encoding: .utf8)
        } else if watch?.contains(name) == true {
          files[file.path] = hex(
            SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)))
        }
      }
      if isDir.boolValue {
        var failure: Error?
        guard
          let walker = fm.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey],
            options: automatic == nil
              ? [.skipsHiddenFiles] : [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, e in
              failure = e
              return false
            })
        else { throw Problem("Cannot enumerate \(name)") }
        for case let f as URL in walker {
          if automatic != nil
            && (["build", "DerivedData", "Pods", "Carthage", "node_modules", "SourcePackages"]
              .contains(f.lastPathComponent)
              || (f.lastPathComponent == "Packages" && sources.contains(name)
                && watch?.contains(f.resolvingSymlinksInPath().path) == true))
          {
            walker.skipDescendants()
          } else if try f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            try add(f)
          }
        }
        if let failure { throw failure }
      } else {
        try add(dir)
      }
    }
    guard !files.isEmpty else { throw Problem("No inputs to snapshot.") }
    return files
  }
}
func waitFor(_ file: URL) throws -> ResultMap {
  for _ in 0..<200 {
    if let data = try? Data(contentsOf: file),
      let obj = try? JSONSerialization.jsonObject(with: data) as? ResultMap
    {
      return obj
    }
    Thread.sleep(forTimeInterval: 0.05)
  }
  throw Problem("No loader acknowledgement for \(file.lastPathComponent).")
}
