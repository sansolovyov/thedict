import Foundation
import Observation
import TheDictCore

/// Parsed representation of a `thedict://` URL or macOS Service lookup request.
///
/// Supported forms:
/// - `thedict://lookup?word=serendipity`
/// - `thedict://lookup?q=serendipity&dict=en-uk`
/// - `thedict://lookup?word=serendipity&scope=group:english&mode=fulltext`
/// - `thedict://lookup/serendipity`
public struct DeepLinkRequest: Equatable, Sendable {
    public let id: UUID
    public let word: String
    public let dictFilter: String?
    public let scopeFilter: String?
    public let mode: SearchMode?
    public let persistScope: Bool

    public init(
        id: UUID = UUID(),
        word: String,
        dictFilter: String? = nil,
        scopeFilter: String? = nil,
        mode: SearchMode? = nil,
        persistScope: Bool = false
    ) {
        self.id = id
        self.word = word
        self.dictFilter = dictFilter
        self.scopeFilter = scopeFilter
        self.mode = mode
        self.persistScope = persistScope
    }

    public static func == (lhs: DeepLinkRequest, rhs: DeepLinkRequest) -> Bool {
        lhs.id == rhs.id &&
            lhs.word == rhs.word &&
            lhs.dictFilter == rhs.dictFilter &&
            lhs.scopeFilter == rhs.scopeFilter &&
            lhs.mode == rhs.mode &&
            lhs.persistScope == rhs.persistScope
    }

    /// Parse a `thedict://` URL into a `DeepLinkRequest`. Returns `nil` for unrelated schemes or hosts.
    public static func parse(_ url: URL) -> DeepLinkRequest? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "thedict" else {
            return nil
        }

        let host = components.host?.lowercased() ?? ""
        guard host.isEmpty || host == "lookup" || host == "search" else {
            return nil
        }

        let items = components.queryItems ?? []
        func queryValue(_ names: String...) -> String? {
            for name in names {
                if let val = items.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value {
                    let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
            return nil
        }

        var word = queryValue("word", "q") ?? ""
        if word.isEmpty {
            // Support shorthand `thedict://lookup/<word>`
            let pathComponent = components.path
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !pathComponent.isEmpty {
                word = pathComponent
            }
        }

        let dictFilter = queryValue("dict", "dictionary")
        let scopeFilter = queryValue("scope")

        let mode: SearchMode?
        if let rawMode = queryValue("mode")?.lowercased() {
            switch rawMode {
            case "fulltext", "full_text", "body":
                mode = .fullText
            case "headwords", "headword":
                mode = .headwords
            default:
                mode = nil
            }
        } else if host == "search" {
            mode = nil
        } else {
            mode = nil
        }

        let persistRaw = queryValue("persist")?.lowercased()
        let persistScope = persistRaw == "1" || persistRaw == "true" || persistRaw == "yes"

        return DeepLinkRequest(
            word: word,
            dictFilter: dictFilter,
            scopeFilter: scopeFilter,
            mode: mode,
            persistScope: persistScope
        )
    }

    /// Build a canonical `thedict://lookup?word=...` URL.
    public static func lookupURL(
        word: String,
        dict: String? = nil,
        scope: String? = nil,
        mode: SearchMode? = nil
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "thedict"
        components.host = "lookup"
        var queryItems: [URLQueryItem] = []
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            queryItems.append(URLQueryItem(name: "word", value: trimmed))
        }
        if let scope, !scope.isEmpty {
            queryItems.append(URLQueryItem(name: "scope", value: scope))
        } else if let dict, !dict.isEmpty {
            queryItems.append(URLQueryItem(name: "dict", value: dict))
        }
        if let mode {
            queryItems.append(URLQueryItem(name: "mode", value: mode == .fullText ? "fulltext" : "headwords"))
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url
    }
}

/// Menu bar or keyboard-triggered UI command routed into `DictionaryRootView`.
public enum AppCommandAction: Equatable, Sendable {
    case browseCatalog
    case manageDictionaries
    case downloadFromURL
    case importFile
    case showBookmarks
    case focusSearch
}

public struct AppCommandRequest: Equatable, Sendable {
    public let id: UUID
    public let action: AppCommandAction

    public init(id: UUID = UUID(), action: AppCommandAction) {
        self.id = id
        self.action = action
    }
}

/// Shared router bridging `.onOpenURL`, macOS Services, menu commands, and cold-start launches into `DictionaryRootView`.
@MainActor
@Observable
public final class DeepLinkRouter {
    public static let shared = DeepLinkRouter()

    public private(set) var pendingRequest: DeepLinkRequest?
    public private(set) var pendingCommand: AppCommandRequest?

    public init() {}

    @discardableResult
    public func handle(_ url: URL) -> Bool {
        guard let request = DeepLinkRequest.parse(url) else {
            return false
        }
        pendingRequest = request
        return true
    }

    public func enqueueLookup(
        word: String,
        dict: String? = nil,
        scope: String? = nil,
        mode: SearchMode? = nil,
        persistScope: Bool = false
    ) {
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingRequest = DeepLinkRequest(
            word: cleaned,
            dictFilter: dict,
            scopeFilter: scope,
            mode: mode,
            persistScope: persistScope
        )
    }

    public func consumePending() -> DeepLinkRequest? {
        guard let req = pendingRequest else { return nil }
        pendingRequest = nil
        return req
    }

    public func enqueueCommand(_ action: AppCommandAction) {
        pendingCommand = AppCommandRequest(action: action)
    }

    public func consumePendingCommand() -> AppCommandRequest? {
        guard let cmd = pendingCommand else { return nil }
        pendingCommand = nil
        return cmd
    }
}
