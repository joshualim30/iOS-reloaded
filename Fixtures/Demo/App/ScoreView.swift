import SwiftUI

struct ScoreView: View {
    private var count = State(wrappedValue: 0)

    #if DEBUG && HOT_RELOAD && targetEnvironment(simulator)
    @ObserveReload private var reload
    #endif

    var body: some View {
        #if DEBUG && HOT_RELOAD && targetEnvironment(simulator)
        let _ = reload
        #endif

        VStack(spacing: 24) {
            Text("Hello, SwiftUI")
                .font(.title2)
                .accessibilityIdentifier("headline")
            Text("\(count.wrappedValue)")
                .font(.system(size: 72, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .accessibilityIdentifier("count")
            Button("Add one") { count.wrappedValue += 1 }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("increment")
        }
        .padding()
    }
}
