import SwiftUI

struct Score {
    private var points = 7

    mutating func increment() { points += 1 }
    var title: String { "blue \(points)" }
    func next(_ step: Int) -> Int { points + step + 0 }
}

struct ScoreView: View {
    let score: Score

    var body: some View {
        ValueView(title: "blue \(score.title)")
    }
}

// Record the value constructed by body without relying on SwiftUI's opaque type.
struct ValueView: View {
    static var observed = ""
    let title: String

    init(title: String) {
        self.title = title
        Self.observed = title
    }

    var body: some View { Text(title) }
}
