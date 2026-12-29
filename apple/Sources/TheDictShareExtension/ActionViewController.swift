#if os(iOS)
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Lightweight iOS Action Extension that receives selected text from Safari, Books, Notes, etc.
/// and hands off immediately to the main app via `thedict://lookup?word=...` (no App Groups required).
@objc(TheDictActionViewController)
public final class TheDictActionViewController: UIViewController {
    private var didStartHandling = false

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStartHandling else { return }
        didStartHandling = true

        Task { @MainActor in
            let text = await extractSharedText()
            if let word = text?.trimmingCharacters(in: .whitespacesAndNewlines),
               !word.isEmpty,
               let url = Self.lookupURL(for: word) {
                openHostApp(url: url)
            }
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    private func extractSharedText() async -> String? {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return nil
        }

        for item in items {
            if let attachments = item.attachments {
                for provider in attachments {
                    if let text = await loadText(from: provider) {
                        return text
                    }
                }
            }
            if let attributed = item.attributedContentText?.string,
               !attributed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return attributed
            }
            if let title = item.attributedTitle?.string,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
        }
        return nil
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        let typeIds = [
            UTType.plainText.identifier,
            UTType.utf8PlainText.identifier,
            UTType.text.identifier,
        ]
        for typeId in typeIds where provider.hasItemConformingToTypeIdentifier(typeId) {
            if let text = await loadItemString(provider: provider, typeIdentifier: typeId) {
                return text
            }
        }
        return nil
    }

    private func loadItemString(provider: NSItemProvider, typeIdentifier: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func lookupURL(for word: String) -> URL? {
        var components = URLComponents()
        components.scheme = "thedict"
        components.host = "lookup"
        components.queryItems = [URLQueryItem(name: "word", value: word)]
        return components.url
    }

    @MainActor
    private func openHostApp(url: URL) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector),
               let imp = current.method(for: selector) {
                typealias OpenURLFn = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, ((Bool) -> Void)?) -> Void
                let fn = unsafeBitCast(imp, to: OpenURLFn.self)
                fn(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
    }
}
#endif
