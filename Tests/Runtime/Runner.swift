import Foundation

@main enum Runner {
    @MainActor private static var notifications = 0

    @MainActor static func main() throws {
        var score = Score()
        score.increment()
        let screen = ScoreView(score: score)

        @MainActor func check(_ expected: String) {
            ValueView.observed = ""
            _ = screen.body
            let actual = "\(score.title) | \(score.next(1)) | \(ValueView.observed)"
            precondition(actual == expected, "Expected \(expected), got \(actual)")
            print(actual)
        }

        let initial = "blue 8 | 9 | blue blue 8"
        let expected = ["red 8 | 19 | red red 8", "green 8 | 29 | green green 8", initial]
        let paths = CommandLine.arguments.dropFirst()
        precondition(paths.count == expected.count)
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("ios-reloaded.didApply"), object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { notifications += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let transport = try Transport()
        check(initial)
        try transport.submit(paths.first!, corrupt: true)
        precondition(notifications == 0)
        check(initial)
        for (index, path) in paths.enumerated() {
            try transport.submit(path)
            precondition(notifications == index + 1, "Expected one main-thread notification per patch")
            check(expected[index])
        }
    }
}
