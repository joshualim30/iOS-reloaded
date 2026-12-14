// Copy into your app target. Define HOT_RELOAD only in the Simulator hot Debug build.
#if DEBUG && HOT_RELOAD && os(iOS) && targetEnvironment(simulator)
import Combine
import SwiftUI

@_cdecl("ios_reloaded_hot_marker")
public func iosReloadedHotMarker() {}

@MainActor
enum ReloadHook {
    static let didApply = Notification.Name("ios-reloaded.didApply")

    /// UIKit and other callers own the token. Capture owners weakly and remove
    /// the token via NotificationCenter.default.removeObserver when finished.
    @discardableResult
    static func observe(_ action: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: didApply, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }
}

@MainActor
private final class ReloadCounter: ObservableObject {
    static let shared = ReloadCounter()
    @Published private(set) var generation: UInt64 = 0
    private var observer: NSObjectProtocol?

    private init() {
        observer = ReloadHook.observe { [weak self] in
            self?.generation &+= 1
        }
    }
}

/// Declare on each participating view, then read `let _ = reload` in body.
/// Avoid .id(reload), which would replace view identity and reset local state.
@MainActor @propertyWrapper
struct ObserveReload: DynamicProperty {
    @ObservedObject private var counter = ReloadCounter.shared
    var wrappedValue: UInt64 { counter.generation }
}

extension View {
    /// Optional callback for app-owned refresh logic, including imperative content.
    @MainActor
    func onHotReload(_ action: @escaping @MainActor () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: ReloadHook.didApply)) { _ in action() }
    }
}
#endif
