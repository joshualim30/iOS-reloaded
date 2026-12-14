import Foundation

/// Compile one generated extension against the module of the *installed* hot build.
/// Only replay semantic options. Never execute a command read from the build log.
public enum PatchCompiler {
    /// Xcode escapes spaces in SwiftFileList entries, including paths under SRCROOT.
    public static func sourcePaths(in list: URL) throws -> Set<String> {
        let text = try String(contentsOf: list, encoding: .utf8)
        return Set(text.split(whereSeparator: \.isNewline).compactMap { line in
            let paths = SwiftJob.words(line)
            guard paths.count == 1, let path = paths.first, path.hasPrefix("/"),
                  path.hasSuffix(".swift") else { return nil }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        })
    }

    public struct Failure: LocalizedError, CustomStringConvertible {
        public enum Stage: String { case recovery, compilation, signing }
        public let stage: Stage
        public let description: String
        public var errorDescription: String? { description }

        init(_ stage: Stage, _ message: String) {
            self.stage = stage
            self.description = message
        }
    }

    /// Preserve the app's binary Swift module and resolved source membership.
    /// A subsequent ordinary Xcode build may replace both in DerivedData.
    public static func freeze(log: String, original: String, module: String, output: String) throws {
        let job = try SwiftJob.recover(log: log, original: original, module: module)
        let manager = FileManager.default
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            let name = module + ".swiftmodule"
            let input = URL(fileURLWithPath: job.moduleDirectory).appendingPathComponent(name)
            try manager.copyItem(at: input.resolvingSymlinksInPath(), to: folder.appendingPathComponent(name))
            try JSONEncoder().encode(job).write(to: folder.appendingPathComponent("job.json"))
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    public static func compile(source: String, log: String, original: String, output: String) throws {
        let job = try SwiftJob.recover(log: log, original: original)
        let destination = URL(fileURLWithPath: output)
        let parent = destination.deletingLastPathComponent()
        let name = "Reload_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let work = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let input = work.appendingPathComponent(name + ".swift")
        let library = work.appendingPathComponent(name + ".dylib")
        try source.write(to: input, atomically: true, encoding: .utf8)
        let arguments = [
            "swiftc", "-emit-library", "-parse-as-library", "-module-name", name,
            "-target", job.target, "-sdk", job.sdk, "-I", job.moduleDirectory,
            "-Onone", "-enable-private-imports",
            // Xcode's explicit module cache belongs to the app build graph.
            "-module-cache-path", parent.appendingPathComponent("PatchModuleCache.noindex").path,
            // References to app declarations are resolved in the running process.
            "-Xlinker", "-undefined", "-Xlinker", "dynamic_lookup"
        ] + job.options + [input.path, "-o", library.path]
        try run("/usr/bin/xcrun", arguments, in: job.cwd, stage: .compilation)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", library.path],
                in: work, stage: .signing)
        try run("/usr/bin/codesign", ["--verify", "--strict", library.path], in: work, stage: .signing)
        // Atomic publication, with one immutable filename per patch.
        try FileManager.default.moveItem(at: library, to: destination)
    }

    private static func run(_ path: String, _ arguments: [String], in directory: URL,
                            stage: Failure.Stage) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let diagnostics = String(decoding: data.suffix(32768), as: UTF8.self)
            throw Failure(stage, "\(stage.rawValue) failed (\(process.terminationStatus)): \(diagnostics)")
        }
    }
}
