import SwiftUI
import TheDictCore
#if canImport(WebKit)
import WebKit

/// Cross-platform Apple `WKWebView` wrapper rendering self-contained HTML from `libthedict`,
/// serving embedded dictionary resources via `thedict-res://`, and intercepting `entry://`
/// cross-reference taps.
public struct ArticleWebView: View {
    public let html: String
    public let library: TheDictLibrary?
    public let onNavigateWord: (String) -> Void

    public init(
        html: String,
        library: TheDictLibrary? = nil,
        onNavigateWord: @escaping (String) -> Void
    ) {
        self.html = html
        self.library = library
        self.onNavigateWord = onNavigateWord
    }

    public var body: some View {
        PlatformWebView(html: html, library: library, onNavigateWord: onNavigateWord)
    }
}

private enum TheDictResourceScheme {
    static let name = "thedict-res"
}

#if os(iOS)
private struct PlatformWebView: UIViewRepresentable {
    let html: String
    let library: TheDictLibrary?
    let onNavigateWord: (String) -> Void

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(onNavigateWord: onNavigateWord)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if let library {
            let handler = ResourceSchemeHandler(library: library)
            config.setURLSchemeHandler(handler, forURLScheme: TheDictResourceScheme.name)
        }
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
    let library: TheDictLibrary?
    let onNavigateWord: (String) -> Void

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(onNavigateWord: onNavigateWord)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if let library {
            let handler = ResourceSchemeHandler(library: library)
            config.setURLSchemeHandler(handler, forURLScheme: TheDictResourceScheme.name)
        }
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

@MainActor
private final class WebCoordinator: NSObject, WKNavigationDelegate {
    var onNavigateWord: (String) -> Void
    var lastHtml: String = ""

    init(onNavigateWord: @escaping (String) -> Void) {
        self.onNavigateWord = onNavigateWord
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else {
            return .allow
        }

        if let scheme = url.scheme?.lowercased(), scheme == "entry" || scheme == "bword" {
            let raw = url.absoluteString
                .replacingOccurrences(of: "\(scheme)://", with: "", options: [.caseInsensitive, .anchored])
            let decoded = raw.removingPercentEncoding ?? raw
            let word = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            if !word.isEmpty {
                onNavigateWord(word)
            }
            return .cancel
        }

        return .allow
    }
}

/// Swift 6 concurrency-safe `WKURLSchemeHandler` serving `thedict-res://<dict_id>/<path>`
/// resources from `TheDictLibrary`.
@MainActor
private final class ResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    private struct PendingTask {
        let schemeTask: any WKURLSchemeTask
        var task: Task<Void, Never>?
    }

    private let library: TheDictLibrary
    private var activeTasks: [ObjectIdentifier: PendingTask] = [:]

    init(library: TheDictLibrary) {
        self.library = library
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == TheDictResourceScheme.name,
              let dictId = url.host(percentEncoded: false),
              !dictId.isEmpty else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        let rawPath = url.path(percentEncoded: false)
        let resourcePath = String(rawPath.drop(while: { $0 == "/" }))
        guard !resourcePath.isEmpty else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        let taskId = ObjectIdentifier(urlSchemeTask)
        let library = self.library

        activeTasks[taskId] = PendingTask(schemeTask: urlSchemeTask, task: nil)

        let task = Task { @MainActor [weak self] in
            do {
                let resource = try await library.getResource(dictId: dictId, path: resourcePath)
                guard let self,
                      !Task.isCancelled,
                      let pending = self.activeTasks.removeValue(forKey: taskId) else {
                    return
                }

                let schemeTask = pending.schemeTask
                if let resource {
                    let response: URLResponse = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": resource.mimeType,
                            "Content-Length": "\(resource.data.count)",
                            "Access-Control-Allow-Origin": "*",
                        ]
                    ) ?? URLResponse(
                        url: url,
                        mimeType: resource.mimeType,
                        expectedContentLength: resource.data.count,
                        textEncodingName: nil
                    )
                    schemeTask.didReceive(response)
                    schemeTask.didReceive(resource.data)
                    schemeTask.didFinish()
                } else if let notFound = HTTPURLResponse(
                    url: url,
                    statusCode: 404,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain; charset=utf-8"]
                ) {
                    schemeTask.didReceive(notFound)
                    schemeTask.didFinish()
                } else {
                    schemeTask.didFailWithError(URLError(.fileDoesNotExist))
                }
            } catch {
                guard let self,
                      !Task.isCancelled,
                      let pending = self.activeTasks.removeValue(forKey: taskId) else {
                    return
                }
                pending.schemeTask.didFailWithError(error)
            }
        }

        activeTasks[taskId]?.task = task
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        if let pending = activeTasks.removeValue(forKey: taskId) {
            pending.task?.cancel()
        }
    }
}
#endif
