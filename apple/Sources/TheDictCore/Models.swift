import Foundation

public enum TheDictTheme: Int32, CaseIterable, Sendable, Codable {
    case light = 0
    case dark = 1
    case sepia = 2

    public var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .sepia: return "Sepia"
        }
    }
}

public enum ThemePreference: String, CaseIterable, Sendable, Codable {
    case auto
    case light
    case dark
    case sepia

    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        case .sepia: return "Sepia"
        }
    }

    public func resolvedTheme(isDark: Bool) -> TheDictTheme {
        switch self {
        case .auto: return isDark ? .dark : .light
        case .light: return .light
        case .dark: return .dark
        case .sepia: return .sepia
        }
    }
}

public enum TheDictCssMode: Int32, CaseIterable, Sendable, Codable {
    case dictWithTheme = 0
    case unified = 1
    case dictRaw = 2

    public var label: String {
        switch self {
        case .dictWithTheme: return "Dictionary + App Theme"
        case .unified: return "Unified Typography"
        case .dictRaw: return "Original Dictionary CSS"
        }
    }
}

public struct DictionaryInfo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let shortTitle: String
    public let description: String
    public let sourceFormat: String
    public var enabled: Bool
    public var sortOrder: Int32
    public var cssMode: Int32
    public let entryCount: Int64
    public let addedAt: Int64
    public var hasBodyFts: Bool

    public init(
        id: String,
        title: String,
        shortTitle: String,
        description: String,
        sourceFormat: String,
        enabled: Bool,
        sortOrder: Int32,
        cssMode: Int32,
        entryCount: Int64,
        addedAt: Int64,
        hasBodyFts: Bool = false
    ) {
        self.id = id
        self.title = title
        self.shortTitle = shortTitle
        self.description = description
        self.sourceFormat = sourceFormat
        self.enabled = enabled
        self.sortOrder = sortOrder
        self.cssMode = cssMode
        self.entryCount = entryCount
        self.addedAt = addedAt
        self.hasBodyFts = hasBodyFts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        shortTitle = try container.decode(String.self, forKey: .shortTitle)
        description = try container.decode(String.self, forKey: .description)
        sourceFormat = try container.decode(String.self, forKey: .sourceFormat)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        sortOrder = try container.decode(Int32.self, forKey: .sortOrder)
        cssMode = try container.decode(Int32.self, forKey: .cssMode)
        entryCount = try container.decode(Int64.self, forKey: .entryCount)
        addedAt = try container.decode(Int64.self, forKey: .addedAt)
        hasBodyFts = try container.decodeIfPresent(Bool.self, forKey: .hasBodyFts) ?? false
    }

    public var sourceFormatLabel: String {
        switch sourceFormat.lowercased() {
        case "stardict": return "StarDict"
        case "dsl": return "Lingvo DSL"
        case "mdict": return "MDict"
        case "slob": return "Slob"
        case "thedict": return "TheDict"
        case "": return "Dictionary"
        default: return sourceFormat.uppercased()
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, description, enabled
        case shortTitle = "short_title"
        case sourceFormat = "source_format"
        case sortOrder = "sort_order"
        case cssMode = "css_mode"
        case entryCount = "entry_count"
        case addedAt = "added_at"
        case hasBodyFts = "has_body_fts"
    }
}

public enum SearchMode: String, CaseIterable, Sendable {
    case headwords
    case fullText

    public var label: String {
        switch self {
        case .headwords: return "Headwords"
        case .fullText: return "Full Text"
        }
    }
}

public struct FullTextIndexingProgress: Sendable, Equatable {
    public let current: UInt64
    public let total: UInt64
    public let dictId: String

    public init(current: UInt64, total: UInt64, dictId: String) {
        self.current = current
        self.total = total
        self.dictId = dictId
    }

    public var fraction: Double {
        guard total > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(current) / Double(total)))
    }

    public var percent: Int {
        Int((fraction * 100.0).rounded())
    }
}

public struct LemmaPackInfo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let lang: String
    public let title: String
    public let source: String
    public var enabled: Bool
    public var sortOrder: Int32
    public let formCount: Int64
    public let addedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, lang, title, source, enabled
        case sortOrder = "sort_order"
        case formCount = "form_count"
        case addedAt = "added_at"
    }
}

public struct DictionaryGroup: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var icon: String
    public var sortOrder: Int32
    public var dictIds: [String]

    public init(
        id: String,
        name: String,
        icon: String = "",
        sortOrder: Int32 = 0,
        dictIds: [String] = []
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.sortOrder = sortOrder
        self.dictIds = dictIds
    }

    public var resolvedIcon: String {
        icon.isEmpty ? "folder" : icon
    }

    enum CodingKeys: String, CodingKey {
        case id, name, icon
        case sortOrder = "sort_order"
        case dictIds = "dict_ids"
    }
}

public enum SearchScope: Hashable, Sendable, Codable {
    case all
    case group(String)
    case dictionary(String)

    public var rawFilter: String? {
        switch self {
        case .all: return nil
        case .group(let id): return "group:\(id)"
        case .dictionary(let id): return id
        }
    }

    public init(rawFilter: String?) {
        guard let raw = rawFilter, !raw.isEmpty else {
            self = .all
            return
        }
        if raw.hasPrefix("group:") {
            let gid = String(raw.dropFirst("group:".count))
            self = gid.isEmpty ? .all : .group(gid)
        } else {
            self = .dictionary(raw)
        }
    }

    public var isAll: Bool {
        if case .all = self { return true }
        return false
    }

    public var isSingleDictionary: Bool {
        if case .dictionary = self { return true }
        return false
    }

    public var groupId: String? {
        if case .group(let id) = self { return id }
        return nil
    }

    public var dictId: String? {
        if case .dictionary(let id) = self { return id }
        return nil
    }
}

public struct SearchHit: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let dictTitle: String
    public let articleId: Int64
    public let snippet: String
    public let snippetHtml: String?
    public let exact: Bool
    public let lemmaFor: String?
    public let matchTier: String?

    public var id: String { "\(dictId):\(articleId):\(word)" }
    public var isBodyMatch: Bool { matchTier == "body" }

    public init(
        word: String,
        normKey: String,
        dictId: String,
        dictTitle: String,
        articleId: Int64,
        snippet: String,
        snippetHtml: String? = nil,
        exact: Bool,
        lemmaFor: String? = nil,
        matchTier: String? = nil
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.dictTitle = dictTitle
        self.articleId = articleId
        self.snippet = snippet
        self.snippetHtml = snippetHtml
        self.exact = exact
        self.lemmaFor = lemmaFor
        self.matchTier = matchTier
    }

    enum CodingKeys: String, CodingKey {
        case word, snippet, exact
        case normKey = "norm_key"
        case dictId = "dict_id"
        case dictTitle = "dict_title"
        case articleId = "article_id"
        case lemmaFor = "lemma_for"
        case snippetHtml = "snippet_html"
        case matchTier = "match_tier"
    }
}

public struct LookupEntryMeta: Codable, Identifiable, Hashable, Sendable {
    public let dictId: String
    public let dictTitle: String
    public let headword: String
    public let articleId: Int64
    public let snippet: String
    public var bookmarked: Bool
    public let lemmaFor: String?

    public var id: String { "\(dictId):\(articleId)" }

    enum CodingKeys: String, CodingKey {
        case headword, snippet, bookmarked
        case dictId = "dict_id"
        case dictTitle = "dict_title"
        case articleId = "article_id"
        case lemmaFor = "lemma_for"
    }
}

public struct LookupSectionMeta: Codable, Identifiable, Hashable, Sendable {
    public let dictId: String
    public let dictTitle: String
    public let dictShortTitle: String
    public let anchorId: String
    public let entryCount: Int

    public var id: String { dictId }

    public init(
        dictId: String,
        dictTitle: String,
        dictShortTitle: String,
        anchorId: String,
        entryCount: Int
    ) {
        self.dictId = dictId
        self.dictTitle = dictTitle
        self.dictShortTitle = dictShortTitle
        self.anchorId = anchorId
        self.entryCount = entryCount
    }

    enum CodingKeys: String, CodingKey {
        case dictId = "dict_id"
        case dictTitle = "dict_title"
        case dictShortTitle = "dict_short_title"
        case anchorId = "anchor_id"
        case entryCount = "entry_count"
    }
}

public struct LookupResult: Codable, Sendable {
    public let query: String
    public let found: Bool
    public let resolvedLemmas: [String]
    public let alsoLemmas: [String]
    public let entries: [LookupEntryMeta]
    public let sections: [LookupSectionMeta]
    public let html: String

    public init(
        query: String,
        found: Bool,
        resolvedLemmas: [String] = [],
        alsoLemmas: [String] = [],
        entries: [LookupEntryMeta],
        sections: [LookupSectionMeta] = [],
        html: String
    ) {
        self.query = query
        self.found = found
        self.resolvedLemmas = resolvedLemmas
        self.alsoLemmas = alsoLemmas
        self.entries = entries
        self.sections = sections
        self.html = html
    }

    enum CodingKeys: String, CodingKey {
        case query, found, entries, sections, html
        case resolvedLemmas = "resolved_lemmas"
        case alsoLemmas = "also_lemmas"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        query = try container.decode(String.self, forKey: .query)
        found = try container.decode(Bool.self, forKey: .found)
        resolvedLemmas = try container.decodeIfPresent([String].self, forKey: .resolvedLemmas) ?? []
        alsoLemmas = try container.decodeIfPresent([String].self, forKey: .alsoLemmas) ?? []
        entries = try container.decode([LookupEntryMeta].self, forKey: .entries)
        sections = try container.decodeIfPresent([LookupSectionMeta].self, forKey: .sections) ?? []
        html = try container.decode(String.self, forKey: .html)
    }
}

public struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let lookedUpAt: Int64

    public var id: String { normKey }

    enum CodingKeys: String, CodingKey {
        case word
        case normKey = "norm_key"
        case dictId = "dict_id"
        case lookedUpAt = "looked_up_at"
    }
}

public struct BookmarkItem: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let snippet: String
    public let createdAt: Int64

    public var id: String { "\(dictId):\(normKey)" }

    enum CodingKeys: String, CodingKey {
        case word, snippet
        case normKey = "norm_key"
        case dictId = "dict_id"
        case createdAt = "created_at"
    }
}

public struct DictionaryResource: Sendable, Hashable {
    public let data: Data
    public let mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

public struct TheDictError: Error, LocalizedError, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
