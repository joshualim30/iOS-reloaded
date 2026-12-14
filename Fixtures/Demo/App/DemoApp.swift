import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            DemoRoot()
        }
    }
}

struct DemoRoot: View {
    private var selectedTab = State(wrappedValue: 0)

    var body: some View {
        TabView(selection: selectedTab.projectedValue) {
            NavigationStack {
                ScoreView()
                    .navigationTitle("Counter")
            }
            .tabItem { Label("SwiftUI", systemImage: "plus.circle") }
            .tag(0)

            UIKitScreen()
                .tabItem { Label("UIKit", systemImage: "rectangle.on.rectangle") }
                .tag(1)
        }
        .onOpenURL { url in
            guard url.scheme == "reloaded-demo" else { return }
            switch url.host {
            case "counter": selectedTab.wrappedValue = 0
            case "uikit": selectedTab.wrappedValue = 1
            default: break
            }
        }
    }
}
