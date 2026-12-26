import UIKit
import SwiftUI
import UniformTypeIdentifiers

@objc(ActionViewController)
final class ActionViewController: UIViewController {
    private var hostingController: UIHostingController<ActionRootView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        resolveSharedURL { [weak self] url in
            DispatchQueue.main.async {
                self?.presentRoot(pageURL: url)
            }
        }
    }

    override var prefersStatusBarHidden: Bool { true }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        [.portrait, .landscapeLeft, .landscapeRight]
    }

    private func presentRoot(pageURL: URL?) {
        let root = ActionRootView(
            pageURL: pageURL,
            hostController: self,
            extensionContext: extensionContext,
            onClose: { [weak self] in
                self?.closeExtension()
            }
        )
        let hosting = UIHostingController(rootView: root)
        hosting.view.backgroundColor = .black
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hosting.didMove(toParent: self)
        hostingController = hosting
    }

    private func closeExtension() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    private func resolveSharedURL(completion: @escaping (URL?) -> Void) {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        if providers.isEmpty {
            completion(nil)
            return
        }

        loadURL(from: providers, index: 0, completion: completion)
    }

    private func loadURL(from providers: [NSItemProvider], index: Int, completion: @escaping (URL?) -> Void) {
        guard index < providers.count else {
            completion(nil)
            return
        }

        let provider = providers[index]
        let urlType = UTType.url.identifier
        let textType = UTType.plainText.identifier

        if provider.hasItemConformingToTypeIdentifier(urlType) {
            provider.loadItem(forTypeIdentifier: urlType, options: nil) { [weak self] item, _ in
                if let url = item as? URL {
                    completion(url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    completion(url)
                } else if let text = item as? String, let url = URL(string: text) {
                    completion(url)
                } else {
                    self?.loadURL(from: providers, index: index + 1, completion: completion)
                }
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(textType) {
            provider.loadItem(forTypeIdentifier: textType, options: nil) { [weak self] item, _ in
                if let text = item as? String, let url = Self.firstURL(in: text) {
                    completion(url)
                } else {
                    self?.loadURL(from: providers, index: index + 1, completion: completion)
                }
            }
            return
        }

        loadURL(from: providers, index: index + 1, completion: completion)
    }

    private static func firstURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let match = detector?.firstMatch(in: trimmed, options: [], range: range), let url = match.url {
            return url
        }
        return nil
    }
}
