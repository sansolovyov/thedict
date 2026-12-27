import SwiftUI
#if canImport(WebKit)
import WebKit

/// Cross-platform Apple `WKWebView` wrapper rendering self-contained HTML from `libthedict`
/// and intercepting `entry://` cross-reference taps.
public struct ArticleWebView: View {
    public let html: String
    public let onNavigateWord: (String) -> Void

    public init(html: String, onNavigateWord: @escaping (String) -> Void) {
        self.html = html
        self.onNavigateWord = onNavigateWord
    }

    public var body: some View {
        PlatformWebView(html: html, onNavigateWord: onNavigateWord)
    }
}

#if os(iOS)
private struct PlatformWebView: UIViewRepresentable {
    let html: String
    let onNavigateWord: (String) -> Void

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(onNavigateWord: onNavigateWord)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onNavigateWord = onNavigateWord
        if context.coordinator.lastHtml != html {
            context.coordinator.lastHtml = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }
}
#elseif os(macOS)
private struct PlatformWebView: NSViewRepresentable {
    let html: String
    let onNavigateWord: (String) -> Void

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(onNavigateWord: onNavigateWord)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onNavigateWord = onNavigateWord
        if context.coordinator.lastHtml != html {
            context.coordinator.lastHtml = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }
}
#endif

private final class WebCoordinator: NSObject, WKNavigationDelegate {
    var onNavigateWord: (String) -> Void
    var lastHtml: String = ""

    init(onNavigateWord: @escaping (String) -> Void) {
        self.onNavigateWord = onNavigateWord
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if let scheme = url.scheme?.lowercased(), scheme == "entry" || scheme == "bword" {
            let raw = url.absoluteString
                .replacingOccurrences(of: "\(scheme)://", with: "", options: [.caseInsensitive, .anchored])
            let decoded = raw.removingPercentEncoding ?? raw
            let word = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            if !word.isEmpty {
                onNavigateWord(word)
            }
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }
}
#endif
