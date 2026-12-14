import Foundation

extension XcodeApp {
  static func projectFile(_ project: String) throws -> String {
    guard project.hasSuffix(".xcodeproj") else { throw Problem("Use a wrapper for workspaces.") }
    let files = ["project.pbxproj", "project.xcproj"].map { project + "/" + $0 }
      .filter { fm.fileExists(atPath: $0) }
    guard files.count == 1, let file = files.first,
      try fm.attributesOfItem(atPath: file)[.type] as? FileAttributeType == .typeRegular
    else { throw Problem("Expected exactly one project.pbxproj or project.xcproj in \(project).") }
    return file
  }

  // A mixed project needs Xcode's source list to disambiguate app entry points.
  static func requiresScope(_ project: String) throws -> Bool {
    let file = try projectFile(project)
    let invalid = Problem(
      "Expected a valid Xcode project with at least one native target in \(file).")
    if file.hasSuffix(".xcproj") {
      let data = try Data(contentsOf: URL(fileURLWithPath: file))
      guard let doc = try JSONSerialization.jsonObject(with: data) as? ResultMap,
        let targets = doc["targets"] as? [ResultMap],
        doc["packages"] == nil || doc["packages"] is [Any]
      else { throw invalid }
      var hasNative = false
      for target in targets {
        func present(_ key: String) -> Bool {
          (target[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        guard present("name") else { throw invalid }
        if let kind = target["kind"] as? String,
          ["aggregate", "external-build-system"].contains(kind)
        {
          continue
        }
        guard present("product-type") || present("full-product-type") else { throw invalid }
        hasNative = true
      }
      guard hasNative else { throw invalid }
      return targets.count > 1 || hasDependencies(doc)
    }

    let text = try run(["/usr/bin/plutil", "-convert", "json", "-o", "-", "--", file])
    guard let doc = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? ResultMap,
      let objects = doc["objects"] as? [String: ResultMap]
    else { throw invalid }
    let kinds = objects.values.compactMap { $0["isa"] as? String }
    let count = kinds.filter { $0 == "PBXNativeTarget" }.count
    guard count > 0, kinds.count == objects.count, !kinds.contains("") else { throw invalid }
    return count > 1
      || kinds.contains {
        $0.contains("Package")
          || [
            "PBXTargetDependency", "PBXAggregateTarget", "PBXLegacyTarget", "PBXContainerItemProxy",
          ].contains($0)
      }
  }

  // XCProj can declare package products in a target's nested build phases.
  private static func hasDependencies(_ value: Any) -> Bool {
    if let list = value as? [Any] { return list.contains(where: hasDependencies) }
    guard let object = value as? ResultMap else { return false }
    return object.contains { key, child in
      if key.hasPrefix("package-") || key.hasSuffix("dependencies") || key.hasSuffix("dependency")
        || [
          "packages", "project-references", "subprojects", "target-members",
          "target-dependency-members",
        ].contains(key)
      {
        return (child as? [Any])?.isEmpty != true
      }
      return hasDependencies(child)
    }
  }
}
