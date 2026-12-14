import Foundation

@main enum Generate {
    static func main() throws {
        let initial = try String(contentsOfFile: "Score.swift", encoding: .utf8)
        var previous = initial
        for (color, offset) in [("red", 10), ("green", 20), ("blue", 0)] {
            let edited = initial.replacingOccurrences(of: "blue", with: color)
                .replacingOccurrences(of: "step + 0", with: "step + \(offset)")
            let patch = try Transformer.patch(before: previous, after: edited,
                                              module: "RuntimeProbe", filename: "Score.swift")
            try patch.write(toFile: "\(color).swift", atomically: true, encoding: .utf8)
            previous = edited
        }
    }
}
