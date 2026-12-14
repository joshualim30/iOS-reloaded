import SwiftUI
import UIKit

struct UIKitScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> DemoController { DemoController() }
    func updateUIViewController(_ controller: DemoController, context: Context) {}
}

final class DemoController: UIViewController {
    private let titleLabel = UILabel()
    private var count = 0

    #if DEBUG && HOT_RELOAD && targetEnvironment(simulator)
    private var reloadObserver: NSObjectProtocol?

    isolated deinit {
        if let reloadObserver {
            NotificationCenter.default.removeObserver(reloadObserver)
        }
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.accessibilityIdentifier = "uikit-headline"

        let button = UIButton(type: .system)
        button.configuration = .filled()
        button.setTitle("Add one", for: .normal)
        button.accessibilityIdentifier = "uikit-increment"
        button.addAction(UIAction { [weak self] _ in
            self?.count += 1
            self?.refresh()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        #if DEBUG && HOT_RELOAD && targetEnvironment(simulator)
        reloadObserver = ReloadHook.observe { [weak self] in self?.refresh() }
        #endif
        refresh()
    }

    func refresh() {
        titleLabel.text = "Hello, UIKit · \(count)"
    }
}
