import Darwin
import Foundation

enum UpdateInstall {
  private static let share = "share/ios-reloaded/"
  private static let receipt = share + "REVISION"
  private static let files =
    ["Loader.dylib", "ReloadHook.swift", "LICENSE", "NOTICE"].map { share + $0 }
    + ["bin/ios-reloaded", receipt]

  static let runningPrefix: URL? = {
    guard let cli = Bundle.main.executableURL?.resolvingSymlinksInPath(),
      cli.lastPathComponent == "ios-reloaded",
      cli.deletingLastPathComponent().lastPathComponent == "bin"
    else { return nil }
    return cli.deletingLastPathComponent().deletingLastPathComponent()
  }()

  static func isCommit(_ text: String) -> Bool {
    text.wholeMatch(of: #/[a-f0-9]{40}/#) != nil
  }

  static func revision(_ prefix: URL) -> String? {
    let file = prefix.appendingPathComponent(receipt)
    guard let attributes = try? fm.attributesOfItem(atPath: file.path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? Int, size <= 41,
      let text = try? String(contentsOf: file, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      text == "unversioned" || isCommit(text)
    else { return nil }
    return text
  }

  struct RollbackFailure: LocalizedError {
    let backup: URL
    var errorDescription: String? {
      "Could not restore all installed files. Previous files retained at \(backup.path)."
    }
  }

  // Swap only the managed files, leaving unrelated files in a shared prefix
  // alone. Save the old copies in the staging area until the receipt is last.
  static func replace(prefix: URL, staged: URL, revision expected: String) throws {
    for base in [prefix, staged] {
      for path in ["bin", "share", "share/ios-reloaded"] + files {
        let url = base.appendingPathComponent(path)
        let kind: FileAttributeType = files.contains(path) ? .typeRegular : .typeDirectory
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == kind else {
          throw Problem("Expected a regular installation without symlinks: \(path)")
        }
      }
    }
    guard isCommit(expected), revision(staged) == expected else {
      throw Problem("Staged revision does not match the downloaded commit.")
    }
    func swap(_ path: String) -> Bool {
      renamex_np(
        prefix.appendingPathComponent(path).path, staged.appendingPathComponent(path).path,
        UInt32(RENAME_SWAP)) == 0
    }
    for (index, path) in files.enumerated() {
      if swap(path) { continue }
      var restored = true
      for previous in files.prefix(index).reversed() {
        if !swap(previous) { restored = false }
      }
      guard restored else { throw RollbackFailure(backup: staged) }
      throw Problem("Cannot replace \(path). Previous installation restored.")
    }
  }
}
