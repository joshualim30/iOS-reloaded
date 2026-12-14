import XCTest

@testable import CLI

final class ProjectTests: XCTestCase {
  private func makeProject() throws -> URL {
    let project = fm.temporaryDirectory.appendingPathComponent("Test \(UUID()).xcodeproj")
    try fm.createDirectory(at: project, withIntermediateDirectories: false)
    addTeardownBlock { try fm.removeItem(at: project) }
    return project
  }

  func testRequiresExactlyOneProjectFile() throws {
    let project = try makeProject()
    XCTAssertThrowsError(try XcodeApp.projectFile(project.path))
    XCTAssertThrowsError(try XcodeApp.projectFile("Example.xcworkspace"))
    let file = project.appendingPathComponent("project.xcproj")
    try Data().write(to: file)
    XCTAssertEqual(try XcodeApp.projectFile(project.path), file.path)
    try Data().write(to: project.appendingPathComponent("project.pbxproj"))
    XCTAssertThrowsError(try XcodeApp.projectFile(project.path))
  }

  func testPBXScope() throws {
    let demo = "Fixtures/Demo/Demo.xcodeproj"
    XCTAssertEqual(try XcodeApp.projectFile(demo), demo + "/project.pbxproj")
    XCTAssertFalse(try XcodeApp.requiresScope(demo))
    let project = try makeProject()
    let file = project.appendingPathComponent("project.pbxproj")
    for kind in [
      "PBXNativeTarget", "PBXTargetDependency", "PBXAggregateTarget",
      "PBXLegacyTarget", "PBXContainerItemProxy", "XCLocalSwiftPackageReference",
    ] {
      let text = "{ objects = { A = { isa = PBXNativeTarget; }; B = { isa = \(kind); }; }; }"
      try Data(text.utf8).write(to: file)
      XCTAssertTrue(try XcodeApp.requiresScope(project.path), kind)
    }
    try Data("{ objects = {}; }".utf8).write(to: file)
    XCTAssertThrowsError(try XcodeApp.requiresScope(project.path))
  }

  func testXCProjScope() throws {
    let project = try makeProject()
    let file = project.appendingPathComponent("project.xcproj")
    let app: ResultMap = ["name": "Demo", "product-type": "application"]
    let full: ResultMap = [
      "name": "Demo", "full-product-type": "com.apple.product-type.application",
    ]
    func scoped(_ doc: ResultMap) throws -> Bool {
      try json(doc).write(to: file)
      return try XcodeApp.requiresScope(project.path)
    }
    XCTAssertFalse(try scoped(["targets": [app]]))
    XCTAssertFalse(try scoped(["targets": [full]]))
    for kind in ["aggregate", "external-build-system"] {
      let helper = ["name": "Helper", "kind": kind]
      XCTAssertTrue(try scoped(["targets": [helper, app]]))
      XCTAssertThrowsError(try scoped(["targets": [helper]]))
    }
    XCTAssertFalse(try scoped(["targets": [app], "packages": []]))
    XCTAssertTrue(try scoped(["targets": [app, ["name": "Peer", "product-type": "framework"]]]))
    XCTAssertTrue(try scoped(["targets": [app], "packages": [["path": "Local"]]]))
    var linked = app
    linked["build-phases"] = [["package-product-members": ["Local"]]]
    XCTAssertTrue(try scoped(["targets": [linked]]))
    XCTAssertTrue(try scoped(["targets": [app], "dependencies": ["Peer"]]))
    XCTAssertThrowsError(try scoped(["targets": []]))
    XCTAssertThrowsError(try scoped(["targets": [["name": "Demo"]]]))
    XCTAssertThrowsError(try scoped(["targets": [app], "packages": "Local"]))
    try Data("invalid".utf8).write(to: file)
    XCTAssertThrowsError(try XcodeApp.requiresScope(project.path))
  }

  func testAppSettingsSelectOneDebugSimulatorApp() throws {
    let app = [
      "PRODUCT_TYPE": "com.apple.product-type.application", "PLATFORM_NAME": "iphonesimulator",
      "CONFIGURATION": "Debug", "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "LOCAL DEBUG", "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
      "FULL_PRODUCT_NAME": "Demo App.app", "PRODUCT_MODULE_NAME": "DemoCore",
    ]
    func settings(_ rows: [String: String]...) throws -> [String: String] {
      try XcodeApp.appSettings(JSONEncoder().encode(rows.map { ["buildSettings": $0] }))
    }
    var watch = app
    watch["PLATFORM_NAME"] = "watchsimulator"
    watch["FULL_PRODUCT_NAME"] = "Demo Watch.app"
    watch["PRODUCT_MODULE_NAME"] = "WatchCore"
    let framework = [
      "PRODUCT_TYPE": "com.apple.product-type.framework", "PLATFORM_NAME": "iphonesimulator",
    ]
    let selected = try settings(framework, watch, app)
    XCTAssertEqual(selected["FULL_PRODUCT_NAME"], "Demo App.app")
    XCTAssertEqual(selected["PRODUCT_MODULE_NAME"], "DemoCore")
    XCTAssertThrowsError(try settings(watch))
    var other = app
    other["FULL_PRODUCT_NAME"] = "Peer.app"
    XCTAssertThrowsError(try settings(app, other))
    other["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUGGING"
    XCTAssertThrowsError(try settings(other))
    other = app
    other["SWIFT_OPTIMIZATION_LEVEL"] = "-O"
    XCTAssertThrowsError(try settings(other))
  }
}
