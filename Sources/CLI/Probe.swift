import Engine
import Foundation
import Transformer

func probe(_ args: [String]) throws -> ResultMap {
  guard args.count == 5 else { throw Problem("probe MODULE ORIGINAL EDITED LOG OUTPUT") }
  let original = URL(fileURLWithPath: args[1]).standardizedFileURL
  let source = try Transformer.patch(
    before: String(contentsOf: original), after: String(contentsOfFile: args[2]), module: args[0],
    filename: original.lastPathComponent)
  try PatchCompiler.compile(
    source: source, log: URL(fileURLWithPath: args[3]).path, original: original.path,
    output: URL(fileURLWithPath: args[4]).path)
  return ["ok": true, "artifact": args[4], "loaded": false]
}
