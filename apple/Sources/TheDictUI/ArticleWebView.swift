import Foundation
import SwiftUI
import TheDictCore

/// Imperative scroll-to-anchor request for `ArticleWebView`.
public struct ArticleScrollRequest: Equatable, Sendable {
    public let id: UUID
    public let anchorId: String

    public init(id: UUID = UUID(), anchorId: String) {
        self.id = id
        self.anchorId = anchorId
    }
}

#if canImport(WebKit)
import WebKit

/// Cross-platform Apple `WKWebView` wrapper rendering self-contained HTML from `libthedict`,
/// serving embedded dictionary resources via `thedict-res://`, intercepting `entry://`
/// cross-reference taps, and bridging Quick Jump scrolling, scroll-spy, and collapsible sections.
public struct ArticleWebView: View {
    public let html: String
    public let library: TheDictLibrary?
    public let collapsedDictIds: Set<String>
    public let scrollRequest: ArticleScrollRequest?
    public let onNavigateWord: (String) -> Void
    public let onActiveSectionChange: ((String) -> Void)?
    public let onSectionToggle: ((String, Bool) -> Void)?

    public init(
        html: String,
        library: TheDictLibrary? = nil,
        collapsedDictIds: Set<String> = [],
        scrollRequest: ArticleScrollRequest? = nil,
        onNavigateWord: @escaping (String) -> Void,
        onActiveSectionChange: ((String) -> Void)? = nil,
        onSectionToggle: ((String, Bool) -> Void)? = nil
    ) {
        self.html = html
        self.library = library
        self.collapsedDictIds = collapsedDictIds
        self.scrollRequest = scrollRequest
        self.onNavigateWord = onNavigateWord
        self.onActiveSectionChange = onActiveSectionChange
        self.onSectionToggle = onSectionToggle
    }

    public var body: some View {
        PlatformWebView(
            html: html,
            library: library,
            collapsedDictIds: collapsedDictIds,
            scrollRequest: scrollRequest,
            onNavigateWord: onNavigateWord,
            onActiveSectionChange: onActiveSectionChange,
            onSectionToggle: onSectionToggle
        )
    }
}

private enum TheDictResourceScheme {
    static let name = "thedict-res"
}

private enum TheDictBridge {
    static let handlerName = "thedict"

    static let userScriptSource = """
    (function() {
      var lockUntil = 0;
      var suppressToggle = false;
      var lastActive = null;
      var rafPending = false;

      function post(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.thedict) {
            window.webkit.messageHandlers.thedict.postMessage(payload);
          }
        } catch (e) {}
      }

      function computeActive() {
        rafPending = false;
        if (Date.now() < lockUntil) return;
        var sections = document.querySelectorAll('.td-dict-section');
        if (sections.length < 2) return;

        var active = sections[0];
        var atBottom = (window.innerHeight + window.scrollY) >= (document.documentElement.scrollHeight - 4);
        if (atBottom) {
          active = sections[sections.length - 1];
        } else {
          for (var i = 0; i < sections.length; i++) {
            var rect = sections[i].getBoundingClientRect();
            if (rect.top <= 32) {
              active = sections[i];
            } else {
              break;
            }
          }
        }
        var dictId = active && active.dataset ? active.dataset.dictId : null;
        if (dictId && dictId !== lastActive) {
          lastActive = dictId;
          post({ type: 'active', dictId: dictId });
        }
      }

      function scheduleActive() {
        if (rafPending) return;
        rafPending = true;
        window.requestAnimationFrame(computeActive);
      }

      window.__tdScrollTo = function(anchorId) {
        var el = document.getElementById(anchorId);
        if (!el) return;
        lockUntil = Date.now() + 400;
        if (el.tagName === 'DETAILS' && !el.open) {
          el.open = true;
        }
        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        var dictId = el.dataset ? el.dataset.dictId : null;
        if (dictId) {
          lastActive = dictId;
          post({ type: 'active', dictId: dictId });
        }
      };

      window.__tdApplyCollapsed = function(dictIds) {
        var set = new Set(Array.isArray(dictIds) ? dictIds : []);
        suppressToggle = true;
        var details = document.querySelectorAll('details.td-dict-section');
        for (var i = 0; i < details.length; i++) {
          var el = details[i];
          var id = el.dataset ? el.dataset.dictId : null;
          if (id) {
            el.open = !set.has(id);
          }
        }
        window.setTimeout(function() {
          suppressToggle = false;
          scheduleActive();
        }, 0);
      };

      var details = document.querySelectorAll('details.td-dict-section');
      for (var i = 0; i < details.length; i++) {
        (function(el) {
          el.addEventListener('toggle', function() {
            if (suppressToggle) return;
            var dictId = el.dataset ? el.dataset.dictId : null;
            if (dictId) {
              post({ type: 'toggle', dictId: dictId, collapsed: !el.open });
            }
            scheduleActive();
          });
        })(details[i]);
      }

      if (document.querySelectorAll('.td-dict-section').length >= 2) {
        window.addEventListener('scroll', scheduleActive, { passive: true });
      }
    })();
    """
}

#if os(iOS)
private struct PlatformWebView: UIViewRepresentable {
    let html: String
    let library: TheDictLibrary?
    let collapsedDictIds: Set<String>
    let scrollRequest: ArticleScrollRequest?
    let onNavigateWord: (String) -> Void
    let onActiveSectionChange: ((String) -> Void)?
    let onSectionToggle: ((String, Bool) -> Void)?

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(
            onNavigateWord: onNavigateWord,
            onActiveSectionChange: onActiveSectionChange,
            onSectionToggle: onSectionToggle
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = makeWebViewConfiguration(library: library, coordinator: context.coordinator)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: webView,
            html: html,
            collapsedDictIds: collapsedDictIds,
            scrollRequest: scrollRequest,
            onNavigateWord: onNavigateWord,
            onActiveSectionChange: onActiveSectionChange,
            onSectionToggle: onSectionToggle
        )
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: WebCoordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: TheDictBridge.handlerName)
    }
}
#elseif os(macOS)
private struct PlatformWebView: NSViewRepresentable {
    let html: String
    let library: TheDictLibrary?
    let collapsedDictIds: Set<String>
    let scrollRequest: ArticleScrollRequest?
    let onNavigateWord: (String) -> Void
    let onActiveSectionChange: ((String) -> Void)?
    let onSectionToggle: ((String, Bool) -> Void)?

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(
            onNavigateWord: onNavigateWord,
            onActiveSectionChange: onActiveSectionChange,
            onSectionToggle: onSectionToggle
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = makeWebViewConfiguration(library: library, coordinator: context.coordinator)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: webView,
            html: html,
            collapsedDictIds: collapsedDictIds,
            scrollRequest: scrollRequest,
            onNavigateWord: onNavigateWord,
            onActiveSectionChange: onActiveSectionChange,
            onSectionToggle: onSectionToggle
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: WebCoordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: TheDictBridge.handlerName)
    }
}
#endif

@MainActor
private func makeWebViewConfiguration(
    library: TheDictLibrary?,
    coordinator: WebCoordinator
) -> WKWebViewConfiguration {
    let config = WKWebViewConfiguration()
    if let library {
        let handler = ResourceSchemeHandler(library: library)
        config.setURLSchemeHandler(handler, forURLScheme: TheDictResourceScheme.name)
    }
    let userScript = WKUserScript(
        source: TheDictBridge.userScriptSource,
        injectionTime: .atDocumentEnd,
        forMainFrameOnly: true
    )
    config.userContentController.addUserScript(userScript)
    config.userContentController.add(WeakScriptMessageHandler(coordinator), name: TheDictBridge.handlerName)
    return config
}

@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: (any WKScriptMessageHandler)?

    init(_ delegate: any WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
private final class WebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var onNavigateWord: (String) -> Void
    var onActiveSectionChange: ((String) -> Void)?
    var onSectionToggle: ((String, Bool) -> Void)?
    var lastHtml: String = ""
    var collapsedDictIds: Set<String> = []
    var lastScrollRequest: ArticleScrollRequest?
    var pendingScrollAnchorId: String?
    var isLoaded: Bool = false

    init(
        onNavigateWord: @escaping (String) -> Void,
        onActiveSectionChange: ((String) -> Void)?,
        onSectionToggle: ((String, Bool) -> Void)?
    ) {
        self.onNavigateWord = onNavigateWord
        self.onActiveSectionChange = onActiveSectionChange
        self.onSectionToggle = onSectionToggle
    }

    func update(
        webView: WKWebView,
        html: String,
        collapsedDictIds: Set<String>,
        scrollRequest: ArticleScrollRequest?,
        onNavigateWord: @escaping (String) -> Void,
        onActiveSectionChange: ((String) -> Void)?,
        onSectionToggle: ((String, Bool) -> Void)?
    ) {
        self.onNavigateWord = onNavigateWord
        self.onActiveSectionChange = onActiveSectionChange
        self.onSectionToggle = onSectionToggle
        self.collapsedDictIds = collapsedDictIds

        if lastHtml != html {
            lastHtml = html
            isLoaded = false
            pendingScrollAnchorId = nil
            webView.loadHTMLString(html, baseURL: nil)
        }

        if scrollRequest != lastScrollRequest {
            lastScrollRequest = scrollRequest
            if let req = scrollRequest {
                if isLoaded {
                    scrollTo(anchorId: req.anchorId, in: webView)
                } else {
                    pendingScrollAnchorId = req.anchorId
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        if !collapsedDictIds.isEmpty {
            applyCollapsed(collapsedDictIds, in: webView)
        }
        if let anchorId = pendingScrollAnchorId {
            pendingScrollAnchorId = nil
            scrollTo(anchorId: anchorId, in: webView)
        }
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

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == TheDictBridge.handlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "active":
            if let dictId = body["dictId"] as? String {
                onActiveSectionChange?(dictId)
            }
        case "toggle":
            if let dictId = body["dictId"] as? String,
               let collapsed = body["collapsed"] as? Bool {
                onSectionToggle?(dictId, collapsed)
            }
        default:
            break
        }
    }

    private func scrollTo(anchorId: String, in webView: WKWebView) {
        guard let data = try? JSONSerialization.data(withJSONObject: [anchorId]),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        webView.evaluateJavaScript("window.__tdScrollTo && window.__tdScrollTo((\(json))[0]);", completionHandler: nil)
    }

    private func applyCollapsed(_ dictIds: Set<String>, in webView: WKWebView) {
        guard let data = try? JSONSerialization.data(withJSONObject: Array(dictIds)),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        webView.evaluateJavaScript("window.__tdApplyCollapsed && window.__tdApplyCollapsed(\(json));", completionHandler: nil)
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
