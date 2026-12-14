import XCTest
@testable import Engine

final class SwiftJobTests: XCTestCase {
    private func recover(_ mutate: (String) -> String = { $0 }) throws -> SwiftJob {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Job \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("My View.swift")
        let log = root.appendingPathComponent("build.log")
        try Data().write(to: source)
        try Data().write(to: root.appendingPathComponent("Example.swiftmodule"))
        try Data(#"My\ View.swift"#.utf8).write(to: root.appendingPathComponent("Inputs.SwiftFileList"))
        let command = """
            cd "\(root.path)"
            builtin-SwiftDriver -- /toolchain/swiftc -module-name Example @Inputs.SwiftFileList -target arm64-apple-ios17.0-simulator -sdk /Platforms/iPhoneSimulator.sdk -Onone -D DEBUG -DHOT_RELOAD -Xfrontend -enable-private-imports -Xfrontend -enable-implicit-dynamic -swift-version 5 -I 'Folder Name' -emit-module-path Example.swiftmodule -Xlinker -dead_strip -cache-compile-job -output-file-map map.json
            """
        try Data(mutate(command).utf8).write(to: log)
        return try SwiftJob.recover(log: log.path, original: source.path)
    }

    func testDriverReplayExcludesCacheAndOutputFlags() throws {
        let job = try recover()
        XCTAssertEqual(job.target, "arm64-apple-ios17.0-simulator")
        XCTAssertEqual(job.options, ["-D", "DEBUG", "-DHOT_RELOAD", "-swift-version", "5", "-I", "Folder Name"])
    }

    func testExplicitModuleBuildDoesNotReuseXcodeCaches() throws {
        let job = try recover {
            $0 + " -module-cache-path old -explicit-module-build -module-cache-path explicit -cas-path cache -enable-bare-slash-regex"
        }
        XCTAssertEqual(job.options, ["-D", "DEBUG", "-DHOT_RELOAD", "-swift-version", "5", "-I", "Folder Name", "-enable-bare-slash-regex"])
    }

    func testFrozenJobSurvivesOverwrittenModuleAndFileList() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Job \(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("A.swift")
        let second = root.appendingPathComponent("B View.swift")
        let module = root.appendingPathComponent("Demo.swiftmodule")
        let list = root.appendingPathComponent("Demo.SwiftFileList")
        let log = root.appendingPathComponent("build.log")
        let pending = root.appendingPathComponent("pending")
        let baseline = root.appendingPathComponent("baseline")
        try Data().write(to: source)
        try Data().write(to: second)
        try Data("hot".utf8).write(to: module)
        try Data("A.swift\nB View.swift".utf8).write(to: list)
        let command = """
            builtin-SwiftDriver -- swiftc -module-name Demo -working-directory "\(root.path)" @Demo.SwiftFileList -target arm64-apple-ios17.0-simulator -sdk /iPhoneSimulator.sdk -Onone -DDEBUG -DHOT_RELOAD -Xfrontend -enable-private-imports -Xfrontend -enable-implicit-dynamic -emit-module-path Demo.swiftmodule
            """
        try Data(command.utf8).write(to: log)
        XCTAssertThrowsError(try PatchCompiler.freeze(log: log.path, original: source.path, module: "Other", output: pending.path))
        try PatchCompiler.freeze(log: log.path, original: source.path, module: "Demo", output: pending.path)
        try fm.moveItem(at: pending, to: baseline)
        try Data("normal".utf8).write(to: module)
        try fm.removeItem(at: list)
        let job = try SwiftJob.recover(log: baseline.path, original: second.path)
        XCTAssertEqual(job.moduleDirectory, baseline.path)
        XCTAssertEqual(try Data(contentsOf: baseline.appendingPathComponent("Demo.swiftmodule")), Data("hot".utf8))
        XCTAssertThrowsError(try SwiftJob.recover(log: baseline.path, original: "/Other.swift"))
        try fm.removeItem(at: baseline.appendingPathComponent("Demo.swiftmodule"))
        XCTAssertThrowsError(try SwiftJob.recover(log: baseline.path, original: source.path))
    }

    func testFrontendWithFilelist() throws {
        let job = try recover { command in
            command.replacingOccurrences(of: "swiftc ", with: "swift-frontend -frontend ")
                .replacingOccurrences(of: "@Inputs", with: "-filelist Inputs")
        }
        XCTAssertEqual(job.sdk, "/Platforms/iPhoneSimulator.sdk")
    }

    func testRejectsNonHotAndNonSimulatorCommands() {
        XCTAssertThrowsError(try recover { $0 + " -O" })
        for token in ["-D DEBUG", "-DHOT_RELOAD", "-enable-private-imports", "-enable-implicit-dynamic",
                      "-Onone", "-simulator", "@Inputs.SwiftFileList", "-emit-module-path"] {
            XCTAssertThrowsError(try recover { $0.replacingOccurrences(of: token, with: "") }, token)
        }
    }

    func testClangDefinesDoNotEnableSwiftConditions() throws {
        XCTAssertThrowsError(try recover { $0.replacingOccurrences(of: "-D DEBUG", with: "-Xcc -DDEBUG") })
        XCTAssertThrowsError(try recover { $0.replacingOccurrences(of: "-DHOT_RELOAD", with: "-Xcc -DHOT_RELOAD") })
        let job = try recover { $0 + " -Xcc -DHEADER_FLAG" }
        XCTAssertEqual(job.options.suffix(2), ["-Xcc", "-DHEADER_FLAG"])
    }
}
