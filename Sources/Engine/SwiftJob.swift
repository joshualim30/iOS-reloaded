import Foundation

struct SwiftJob: Codable {
    let module: String
    let sources: Set<String>
    let cwd: URL
    let target: String
    let sdk: String
    let moduleDirectory: String
    let options: [String]

    static func recover(log: String, original: String, module expected: String? = nil) throws -> SwiftJob {
        let url = URL(fileURLWithPath: log)
        var directoryFlag: ObjCBool = false
        guard FileManager.default.fileExists(atPath: log, isDirectory: &directoryFlag) else {
            throw PatchCompiler.Failure(.recovery, "Missing hot build baseline.")
        }
        if directoryFlag.boolValue {
            let path = URL(fileURLWithPath: original).standardizedFileURL.resolvingSymlinksInPath().path
            guard let data = try? Data(contentsOf: url.appendingPathComponent("job.json")),
                  let job = try? JSONDecoder().decode(Self.self, from: data),
                  (expected == nil || expected == job.module), job.sources.contains(path),
                  FileManager.default.fileExists(atPath: url.appendingPathComponent(job.module + ".swiftmodule").path)
            else { throw PatchCompiler.Failure(.recovery, "Missing frozen module or source outside hot build.") }
            return job.relocated(to: url.path)
        }
        let text = try String(contentsOfFile: log, encoding: .utf8)
        let file = URL(fileURLWithPath: original).standardizedFileURL.resolvingSymlinksInPath()
        var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        var frontend: SwiftJob?
        var failure = "No Swift compiler job for \(file.lastPathComponent). Capture a fresh verbose hot build including SwiftDriver commands and SwiftFileList files."
        for line in text.split(whereSeparator: \.isNewline) {
            if line.drop(while: \.isWhitespace).hasPrefix("cd ") {
                let tokens = words(line)
                if tokens.count == 2 { directory = URL(fileURLWithPath: tokens[1], relativeTo: directory) }
                continue
            }
            guard line.contains("swiftc ") || line.contains("swift-frontend ") ||
                    line.contains("swiftc\" ") || line.contains("swift-frontend\" ") else { continue }
            let tokens = words(line)
            guard let start = tokens.firstIndex(where: {
                ["swiftc", "swift-frontend"].contains(($0 as NSString).lastPathComponent)
            }) else { continue }
            let args = Array(tokens.dropFirst(start + 1))
            func value(_ key: String) -> String? {
                guard let index = args.lastIndex(of: key), index + 1 < args.count else { return nil }
                return args[index + 1]
            }
            let cwd = value("-working-directory").map { URL(fileURLWithPath: $0, relativeTo: directory) } ?? directory
            func resolve(_ path: String) -> URL {
                URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL
            }
            func matches(_ path: String) -> Bool {
                path.hasSuffix(file.lastPathComponent) && resolve(path).resolvingSymlinksInPath().path == file.path
            }
            var sources = args
            for argument in args where argument.hasPrefix("@") || argument == "-filelist" {
                let path = argument == "-filelist" ? value("-filelist") ?? "" : String(argument.dropFirst())
                guard !path.isEmpty, let content = try? String(contentsOf: resolve(path), encoding: .utf8) else { continue }
                for entry in content.split(whereSeparator: \.isNewline) {
                    if entry.hasSuffix(".swift"), FileManager.default.fileExists(atPath: resolve(String(entry)).path) {
                        sources.append(String(entry))
                    } else { sources += words(entry) }
                }
            }
            guard sources.contains(where: matches) else { continue }
            guard let target = value("-target"), target.hasSuffix("-simulator"),
                  target.contains("-apple-ios"), let sdk = value("-sdk"),
                  sdk.lowercased().contains("iphonesimulator") else {
                failure = "A matching iOS Simulator compiler job is required."
                continue
            }
            let (options, conditions) = replayOptions(args)
            let optimization = args.last { ["-Onone", "-O", "-Osize", "-Ounchecked"].contains($0) }
            guard optimization == "-Onone", args.contains("-enable-implicit-dynamic"),
                  args.contains("-enable-private-imports"),
                  conditions.contains("DEBUG"), conditions.contains("HOT_RELOAD") else {
                failure = "Baseline requires -Onone, DEBUG, HOT_RELOAD, -enable-implicit-dynamic and -enable-private-imports."
                continue
            }
            guard let module = value("-module-name"), !module.isEmpty, !module.contains("/"),
                  expected == nil || expected == module else { continue }
            let moduleName = module + ".swiftmodule"
            var candidates: [URL] = []
            if let emitted = value("-emit-module-path") {
                candidates.append(resolve(emitted).deletingLastPathComponent())
            }
            for i in args.indices where args[i] == "-I" && i + 1 < args.count {
                candidates.append(resolve(args[i + 1]))
            }
            guard let parent = candidates.first(where: {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(moduleName).path)
            }) else {
                failure = "Missing \(moduleName). Build the simulator target with DEFINES_MODULE=YES."
                continue
            }
            let inputs = sources.filter { $0.hasSuffix(".swift") && !$0.hasPrefix("-") }
                .map { resolve($0).resolvingSymlinksInPath().path }
            let job = SwiftJob(module: module, sources: Set(inputs), cwd: cwd, target: target, sdk: resolve(sdk).path,
                               moduleDirectory: parent.path, options: options)
            if tokens[start].hasSuffix("swiftc") { return job }
            frontend = job
        }
        if let frontend { return frontend }
        throw PatchCompiler.Failure(.recovery, failure)
    }

    func relocated(to directory: String) -> Self {
        Self(module: module, sources: sources, cwd: cwd, target: target, sdk: sdk,
             moduleDirectory: directory, options: options)
    }

    /// Intentionally omit output maps, incremental jobs, CAS keys, explicit module
    /// graphs, plug-ins and linker flags belonging to the original app compilation.
    private static func replayOptions(_ arguments: [String]) -> ([String], Set<String>) {
        let pairs: Set<String> = [
            "-I", "-F", "-Fsystem", "-D", "-swift-version", "-default-isolation",
            "-enable-upcoming-feature", "-enable-experimental-feature",
            "-disable-upcoming-feature", "-disable-experimental-feature",
            "-package-name", "-module-alias", "-define-availability"
        ]
        var result = [String]()
        // Forward Clang defines for headers, but only Swift -D enables a Swift #if.
        var conditions = Set<String>()
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            i += 1
            if pairs.contains(arg), i < arguments.count {
                if arg == "-D" { conditions.insert(arguments[i]) }
                result += [arg, arguments[i]]
                i += 1
            } else if arg == "-Xcc" || arg == "-Xfrontend" || arg == "-Xlinker" {
                guard i < arguments.count else { break }
                let flag = arguments[i]
                i += 1
                if arg == "-Xcc", ["-I", "-F", "-D", "-fmodule-map-file="].contains(where: {
                    flag.hasPrefix($0) && flag.count > $0.count
                }) {
                    result += [arg, flag]
                }
            } else if arg.hasPrefix("-D") || arg.hasPrefix("-I") || arg.hasPrefix("-F") ||
                        arg.hasPrefix("-strict-concurrency=") || arg == "-enable-testing" || arg == "-enable-bare-slash-regex" {
                if arg.hasPrefix("-D") { conditions.insert(String(arg.dropFirst(2))) }
                result.append(arg)
            }
        }
        return (result, conditions)
    }

    /// Tokenize escaped Xcode command lines without evaluating substitutions.
    static func words(_ line: Substring) -> [String] {
        var result = [String]()
        var word = ""
        var quote: Character?
        var escaped = false
        for c in line {
            if escaped { word.append(c); escaped = false }
            else if c == "\\", quote != "'" { escaped = true }
            else if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
            } else if c == "\"" || c == "'" { quote = c }
            else if c.isWhitespace {
                if !word.isEmpty { result.append(word); word = "" }
            } else { word.append(c) }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }
}
