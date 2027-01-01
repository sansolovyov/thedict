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
    public let indexLanguage: String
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
        indexLanguage: String = "",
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
        self.indexLanguage = indexLanguage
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
        indexLanguage = try container.decodeIfPresent(String.self, forKey: .indexLanguage) ?? ""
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
        case indexLanguage = "index_language"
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

public struct WordOfTheDay: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let dictTitle: String
    public let dictShortTitle: String
    public let articleId: Int64
    public let snippet: String

    public var id: String { "\(dictId):\(articleId):\(normKey)" }

    public init(
        word: String,
        normKey: String,
        dictId: String,
        dictTitle: String,
        dictShortTitle: String,
        articleId: Int64,
        snippet: String
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.dictTitle = dictTitle
        self.dictShortTitle = dictShortTitle
        self.articleId = articleId
        self.snippet = snippet
    }

    enum CodingKeys: String, CodingKey {
        case word, snippet
        case normKey = "norm_key"
        case dictId = "dict_id"
        case dictTitle = "dict_title"
        case dictShortTitle = "dict_short_title"
        case articleId = "article_id"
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

public struct PronunciationEntry: Codable, Hashable, Sendable {
    public let ipa: String
    public let label: String?
    public let respelling: String?

    public init(ipa: String, label: String? = nil, respelling: String? = nil) {
        self.ipa = ipa
        self.label = label
        self.respelling = respelling
    }
}

public struct LookupSectionMeta: Codable, Identifiable, Hashable, Sendable {
    public let dictId: String
    public let dictTitle: String
    public let dictShortTitle: String
    public let anchorId: String
    public let entryCount: Int
    public let indexLanguage: String
    public let headword: String
    public let audioUrls: [String]
    public let pronunciations: [PronunciationEntry]

    public var id: String { dictId }

    public init(
        dictId: String,
        dictTitle: String,
        dictShortTitle: String,
        anchorId: String,
        entryCount: Int,
        indexLanguage: String = "",
        headword: String = "",
        audioUrls: [String] = [],
        pronunciations: [PronunciationEntry] = []
    ) {
        self.dictId = dictId
        self.dictTitle = dictTitle
        self.dictShortTitle = dictShortTitle
        self.anchorId = anchorId
        self.entryCount = entryCount
        self.indexLanguage = indexLanguage
        self.headword = headword
        self.audioUrls = audioUrls
        self.pronunciations = pronunciations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dictId = try container.decode(String.self, forKey: .dictId)
        dictTitle = try container.decode(String.self, forKey: .dictTitle)
        dictShortTitle = try container.decode(String.self, forKey: .dictShortTitle)
        anchorId = try container.decode(String.self, forKey: .anchorId)
        entryCount = try container.decode(Int.self, forKey: .entryCount)
        indexLanguage = try container.decodeIfPresent(String.self, forKey: .indexLanguage) ?? ""
        headword = try container.decodeIfPresent(String.self, forKey: .headword) ?? ""
        audioUrls = try container.decodeIfPresent([String].self, forKey: .audioUrls) ?? []
        pronunciations = try container.decodeIfPresent([PronunciationEntry].self, forKey: .pronunciations) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case dictId = "dict_id"
        case dictTitle = "dict_title"
        case dictShortTitle = "dict_short_title"
        case anchorId = "anchor_id"
        case entryCount = "entry_count"
        case indexLanguage = "index_language"
        case headword
        case audioUrls = "audio_urls"
        case pronunciations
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

public enum HistorySortMode: Int32, CaseIterable, Sendable, Codable {
    case recent = 0
    case mostLookedUp = 1

    public var label: String {
        switch self {
        case .recent: return "Recent"
        case .mostLookedUp: return "Frequent"
        }
    }
}

public struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let lookedUpAt: Int64
    public let lookupCount: Int64

    public var id: String { normKey }

    public init(
        word: String,
        normKey: String,
        dictId: String = "",
        lookedUpAt: Int64,
        lookupCount: Int64 = 1
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.lookedUpAt = lookedUpAt
        self.lookupCount = lookupCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        word = try container.decode(String.self, forKey: .word)
        normKey = try container.decode(String.self, forKey: .normKey)
        dictId = try container.decodeIfPresent(String.self, forKey: .dictId) ?? ""
        lookedUpAt = try container.decode(Int64.self, forKey: .lookedUpAt)
        lookupCount = try container.decodeIfPresent(Int64.self, forKey: .lookupCount) ?? 1
    }

    enum CodingKeys: String, CodingKey {
        case word
        case normKey = "norm_key"
        case dictId = "dict_id"
        case lookedUpAt = "looked_up_at"
        case lookupCount = "lookup_count"
    }
}

public struct BookmarkItem: Codable, Identifiable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let snippet: String
    public var note: String
    public var collection: String
    public let createdAt: Int64
    public let updatedAt: Int64

    public var id: String { "\(dictId):\(normKey)" }

    public init(
        word: String,
        normKey: String,
        dictId: String = "",
        snippet: String = "",
        note: String = "",
        collection: String = "",
        createdAt: Int64,
        updatedAt: Int64? = nil
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.snippet = snippet
        self.note = note
        self.collection = collection
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        word = try container.decode(String.self, forKey: .word)
        normKey = try container.decode(String.self, forKey: .normKey)
        dictId = try container.decodeIfPresent(String.self, forKey: .dictId) ?? ""
        snippet = try container.decodeIfPresent(String.self, forKey: .snippet) ?? ""
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        collection = try container.decodeIfPresent(String.self, forKey: .collection) ?? ""
        let created = try container.decode(Int64.self, forKey: .createdAt)
        createdAt = created
        updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? created
    }

    enum CodingKeys: String, CodingKey {
        case word, snippet, note, collection
        case normKey = "norm_key"
        case dictId = "dict_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct BookmarkCollectionInfo: Codable, Identifiable, Hashable, Sendable {
    public let name: String
    public let count: Int64

    public var id: String { name }

    public init(name: String, count: Int64) {
        self.name = name
        self.count = count
    }
}

// MARK: - Cross-Device Sync Models

public struct SyncHistoryRecord: Codable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let lookedUpAt: Int64
    public let lookupCount: Int64
    public let deletedAt: Int64

    public init(
        word: String,
        normKey: String,
        dictId: String = "",
        lookedUpAt: Int64,
        lookupCount: Int64 = 1,
        deletedAt: Int64 = 0
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.lookedUpAt = lookedUpAt
        self.lookupCount = lookupCount
        self.deletedAt = deletedAt
    }

    enum CodingKeys: String, CodingKey {
        case word
        case normKey = "norm_key"
        case dictId = "dict_id"
        case lookedUpAt = "looked_up_at"
        case lookupCount = "lookup_count"
        case deletedAt = "deleted_at"
    }
}

public struct SyncBookmarkRecord: Codable, Hashable, Sendable {
    public let word: String
    public let normKey: String
    public let dictId: String
    public let snippet: String
    public let note: String
    public let collection: String
    public let createdAt: Int64
    public let updatedAt: Int64
    public let deletedAt: Int64

    public init(
        word: String,
        normKey: String,
        dictId: String = "",
        snippet: String = "",
        note: String = "",
        collection: String = "",
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64 = 0
    ) {
        self.word = word
        self.normKey = normKey
        self.dictId = dictId
        self.snippet = snippet
        self.note = note
        self.collection = collection
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    enum CodingKeys: String, CodingKey {
        case word, snippet, note, collection
        case normKey = "norm_key"
        case dictId = "dict_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct SyncGroupRecord: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let icon: String
    public let sortOrder: Int32
    public let dictIds: [String]
    public let updatedAt: Int64
    public let deletedAt: Int64

    public init(
        id: String,
        name: String,
        icon: String = "",
        sortOrder: Int32 = 0,
        dictIds: [String] = [],
        updatedAt: Int64,
        deletedAt: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.sortOrder = sortOrder
        self.dictIds = dictIds
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, icon
        case sortOrder = "sort_order"
        case dictIds = "dict_ids"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct SyncPayload: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Int64
    public let history: [SyncHistoryRecord]
    public let bookmarks: [SyncBookmarkRecord]
    public let groups: [SyncGroupRecord]

    public init(
        schemaVersion: Int = 1,
        exportedAt: Int64 = 0,
        history: [SyncHistoryRecord] = [],
        bookmarks: [SyncBookmarkRecord] = [],
        groups: [SyncGroupRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.history = history
        self.bookmarks = bookmarks
        self.groups = groups
    }

    public var isEmpty: Bool {
        history.isEmpty && bookmarks.isEmpty && groups.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case history, bookmarks, groups
        case schemaVersion = "schema_version"
        case exportedAt = "exported_at"
    }
}

public struct SyncMergeSummary: Codable, Hashable, Sendable {
    public let historyMerged: Int
    public let bookmarksMerged: Int
    public let groupsMerged: Int

    public init(historyMerged: Int = 0, bookmarksMerged: Int = 0, groupsMerged: Int = 0) {
        self.historyMerged = historyMerged
        self.bookmarksMerged = bookmarksMerged
        self.groupsMerged = groupsMerged
    }

    public var totalMerged: Int {
        historyMerged + bookmarksMerged + groupsMerged
    }

    enum CodingKeys: String, CodingKey {
        case historyMerged = "history_merged"
        case bookmarksMerged = "bookmarks_merged"
        case groupsMerged = "groups_merged"
    }
}

public enum SyncProvider: String, CaseIterable, Sendable, Codable {
    case off
    case iCloud

    public var label: String {
        switch self {
        case .off: return "Off"
        case .iCloud: return "iCloud"
        }
    }
}

public enum SyncStatus: Sendable, Equatable {
    case disabled
    case unavailable(String)
    case idle(lastSyncedAt: Date?)
    case syncing
    case error(String)

    public var descriptionText: String {
        switch self {
        case .disabled:
            return "Sync is off"
        case .unavailable(let reason):
            return reason
        case .idle(let date):
            if let date {
                return "Last synced \(date.formatted(date: .omitted, time: .shortened))"
            }
            return "Ready to sync"
        case .syncing:
            return "Syncing…"
        case .error(let msg):
            return "Sync error: \(msg)"
        }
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
