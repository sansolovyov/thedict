import Foundation
import CTheDict

/// Thread-safe Swift actor wrapping the Zig `libthedict` C ABI.
public actor TheDictLibrary {
    private struct HandleBox: @unchecked Sendable {
        let rawValue: OpaquePointer
    }

    private let handleBox: HandleBox
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    public let dataDirectory: URL

    private var handle: OpaquePointer { handleBox.rawValue }

    public init(dataDirectory: URL) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        guard let ptr = dataDirectory.path.withCString({ cPath in
            thedict_open(cPath, &errPtr)
        }) else {
            let msg = Self.consumeString(errPtr) ?? "Failed to open dictionary library"
            throw TheDictError(msg)
        }
        self.dataDirectory = dataDirectory
        self.handleBox = HandleBox(rawValue: ptr)
    }

    deinit {
        thedict_close(handleBox.rawValue)
    }

    // MARK: - Dictionaries

    public func listDictionaries() throws -> [DictionaryInfo] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_dictionaries(h, &err)
        }
        return try decode([DictionaryInfo].self, from: json)
    }

    public func importMdict(mdxURL: URL, mddURL: URL? = nil, cssURL: URL? = nil) throws -> DictionaryInfo {
        let h = handle
        let json = try mdxURL.path.withCString { mdx in
            try Self.withOptionalCString(mddURL?.path) { mdd in
                try Self.withOptionalCString(cssURL?.path) { css in
                    try Self.callString { err in
                        thedict_import_mdict(h, mdx, mdd, css, &err)
                    }
                }
            }
        }
        return try decode(DictionaryInfo.self, from: json)
    }

    public func importSlob(url: URL) throws -> DictionaryInfo {
        let h = handle
        let json = try url.path.withCString { path in
            try Self.callString { err in
                thedict_import_slob(h, path, &err)
            }
        }
        return try decode(DictionaryInfo.self, from: json)
    }

    public func importStardict(ifoURL: URL) throws -> DictionaryInfo {
        try importStardict(ifoPath: ifoURL.path)
    }

    public func importStardict(ifoPath: String) throws -> DictionaryInfo {
        let h = handle
        let json = try ifoPath.withCString { path in
            try Self.callString { err in
                thedict_import_stardict(h, path, &err)
            }
        }
        return try decode(DictionaryInfo.self, from: json)
    }

    public func importDsl(url: URL) throws -> DictionaryInfo {
        try importDsl(path: url.path)
    }

    public func importDsl(path: String) throws -> DictionaryInfo {
        let h = handle
        let json = try path.withCString { cPath in
            try Self.callString { err in
                thedict_import_dsl(h, cPath, &err)
            }
        }
        return try decode(DictionaryInfo.self, from: json)
    }

    public func attachDictionary(url: URL) throws -> DictionaryInfo {
        let h = handle
        let json = try url.path.withCString { path in
            try Self.callString { err in
                thedict_attach_dict(h, path, &err)
            }
        }
        return try decode(DictionaryInfo.self, from: json)
    }

    public func setEnabled(_ enabled: Bool, dictId: String) throws {
        let h = handle
        try dictId.withCString { id in
            try Self.callStatus { err in
                thedict_set_dictionary_enabled(h, id, enabled ? 1 : 0, &err)
            }
        }
    }

    public func setCssMode(_ mode: TheDictCssMode, dictId: String) throws {
        let h = handle
        try dictId.withCString { id in
            try Self.callStatus { err in
                thedict_set_dictionary_css_mode(h, id, mode.rawValue, &err)
            }
        }
    }

    public func setOrder(_ dictIds: [String]) throws {
        guard !dictIds.isEmpty else { return }
        let h = handle
        let cStrings = dictIds.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
        try constPtrs.withUnsafeBufferPointer { buf in
            try Self.callStatus { err in
                thedict_set_dictionary_order(h, buf.baseAddress, buf.count, &err)
            }
        }
    }

    public func removeDictionary(dictId: String, deleteFile: Bool = true) throws {
        let h = handle
        try dictId.withCString { id in
            try Self.callStatus { err in
                thedict_remove_dictionary(h, id, deleteFile ? 1 : 0, &err)
            }
        }
    }

    // MARK: - Lemma Packs (Morphology)

    public func importLemmasTsv(url: URL, lang: String = "", title: String = "") throws -> LemmaPackInfo {
        let h = handle
        let json = try url.path.withCString { path in
            try lang.withCString { cLang in
                try title.withCString { cTitle in
                    try Self.callString { err in
                        thedict_import_lemmas_tsv(h, path, cLang, cTitle, &err)
                    }
                }
            }
        }
        return try decode(LemmaPackInfo.self, from: json)
    }

    public func attachLemmaPack(url: URL) throws -> LemmaPackInfo {
        let h = handle
        let json = try url.path.withCString { path in
            try Self.callString { err in
                thedict_attach_lemma_pack(h, path, &err)
            }
        }
        return try decode(LemmaPackInfo.self, from: json)
    }

    public func listLemmaPacks() throws -> [LemmaPackInfo] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_lemma_packs(h, &err)
        }
        return try decode([LemmaPackInfo].self, from: json)
    }

    public func setLemmaPackEnabled(_ enabled: Bool, packId: String) throws {
        let h = handle
        try packId.withCString { id in
            try Self.callStatus { err in
                thedict_set_lemma_pack_enabled(h, id, enabled ? 1 : 0, &err)
            }
        }
    }

    public func removeLemmaPack(packId: String, deleteFile: Bool = true) throws {
        let h = handle
        try packId.withCString { id in
            try Self.callStatus { err in
                thedict_remove_lemma_pack(h, id, deleteFile ? 1 : 0, &err)
            }
        }
    }

    // MARK: - Groups

    public func listGroups() throws -> [DictionaryGroup] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_groups(h, &err)
        }
        return try decode([DictionaryGroup].self, from: json)
    }

    public func saveGroup(
        id: String? = nil,
        name: String,
        icon: String = "",
        dictIds: [String]
    ) throws -> DictionaryGroup {
        let h = handle
        let cStrings = dictIds.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }

        let json = try Self.withOptionalCString(id) { cId in
            try name.withCString { cName in
                try icon.withCString { cIcon in
                    if constPtrs.isEmpty {
                        return try Self.callString { err in
                            thedict_save_group(h, cId, cName, cIcon, nil, 0, &err)
                        }
                    }
                    return try constPtrs.withUnsafeBufferPointer { buf in
                        try Self.callString { err in
                            thedict_save_group(h, cId, cName, cIcon, buf.baseAddress, buf.count, &err)
                        }
                    }
                }
            }
        }
        return try decode(DictionaryGroup.self, from: json)
    }

    public func deleteGroup(id: String) throws {
        let h = handle
        try id.withCString { cId in
            try Self.callStatus { err in
                thedict_delete_group(h, cId, &err)
            }
        }
    }

    public func setGroupOrder(_ groupIds: [String]) throws {
        guard !groupIds.isEmpty else { return }
        let h = handle
        let cStrings = groupIds.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
        try constPtrs.withUnsafeBufferPointer { buf in
            try Self.callStatus { err in
                thedict_set_group_order(h, buf.baseAddress, buf.count, &err)
            }
        }
    }

    // MARK: - Search & Lookup

    public func search(query: String, scope: SearchScope, limit: UInt32 = 40) throws -> [SearchHit] {
        try search(query: query, dictId: scope.rawFilter, limit: limit)
    }

    public func search(query: String, dictId: String? = nil, limit: UInt32 = 40) throws -> [SearchHit] {
        let hits = try searchCore(query: query, dictId: dictId, limit: limit, extraLemmas: [])
        let hasExactOrLemma = hits.contains { $0.exact || $0.lemmaFor != nil }
        if !hasExactOrLemma {
            let platformLemmas = AppleLemmatizer.lemmas(for: query)
            if !platformLemmas.isEmpty {
                return try searchCore(query: query, dictId: dictId, limit: limit, extraLemmas: platformLemmas)
            }
        }
        return hits
    }

    public func search(
        query: String,
        dictId: String? = nil,
        limit: UInt32 = 40,
        extraLemmas: [String]
    ) throws -> [SearchHit] {
        try searchCore(query: query, dictId: dictId, limit: limit, extraLemmas: extraLemmas)
    }

    private func searchCore(
        query: String,
        dictId: String?,
        limit: UInt32,
        extraLemmas: [String]
    ) throws -> [SearchHit] {
        let h = handle
        let json: String
        if extraLemmas.isEmpty {
            json = try query.withCString { q in
                try Self.withOptionalCString(dictId) { filter in
                    try Self.callString { err in
                        thedict_search(h, q, filter, limit, &err)
                    }
                }
            }
        } else {
            let cStrings = extraLemmas.map { strdup($0) }
            defer { cStrings.forEach { free($0) } }
            let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
            json = try query.withCString { q in
                try Self.withOptionalCString(dictId) { filter in
                    try constPtrs.withUnsafeBufferPointer { buf in
                        try Self.callString { err in
                            thedict_search_ex(h, q, filter, limit, buf.baseAddress, buf.count, &err)
                        }
                    }
                }
            }
        }
        return try decode([SearchHit].self, from: json)
    }

    public func searchFullText(query: String, dictId: String? = nil, limit: UInt32 = 40) throws -> [SearchHit] {
        let h = handle
        let json = try query.withCString { q in
            try Self.withOptionalCString(dictId) { filter in
                try Self.callString { err in
                    thedict_search_fulltext(h, q, filter, limit, &err)
                }
            }
        }
        return try decode([SearchHit].self, from: json)
    }

    public func randomEntry(scope: SearchScope = .all, seed: UInt64) throws -> WordOfTheDay? {
        let h = handle
        let json = try Self.withOptionalCString(scope.rawFilter) { filter in
            try Self.callString { err in
                thedict_random_entry(h, filter, seed, &err)
            }
        }
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" {
            return nil
        }
        return try decode(WordOfTheDay.self, from: trimmed)
    }

    private final class ProgressBox: @unchecked Sendable {
        let handler: @Sendable (FullTextIndexingProgress) -> Void
        init(_ handler: @escaping @Sendable (FullTextIndexingProgress) -> Void) {
            self.handler = handler
        }
    }

    public func buildFullTextIndex(
        dictId: String? = nil,
        onProgress: (@Sendable (FullTextIndexingProgress) -> Void)? = nil
    ) throws {
        let h = handle
        if let onProgress {
            let box = ProgressBox(onProgress)
            let unmanaged = Unmanaged.passRetained(box)
            defer { unmanaged.release() }

            let cCallback: TheDictProgressCallback = { current, total, cDictId, userData in
                guard let userData else { return }
                let target = Unmanaged<ProgressBox>.fromOpaque(userData).takeUnretainedValue()
                let id = cDictId.map { String(cString: $0) } ?? ""
                target.handler(FullTextIndexingProgress(current: current, total: total, dictId: id))
            }

            try Self.withOptionalCString(dictId) { filter in
                try Self.callStatus { err in
                    thedict_build_fulltext_index(h, filter, cCallback, unmanaged.toOpaque(), &err)
                }
            }
        } else {
            try Self.withOptionalCString(dictId) { filter in
                try Self.callStatus { err in
                    thedict_build_fulltext_index(h, filter, nil, nil, &err)
                }
            }
        }
    }

    public func dropFullTextIndex(dictId: String) throws {
        let h = handle
        try dictId.withCString { id in
            try Self.callStatus { err in
                thedict_drop_fulltext_index(h, id, &err)
            }
        }
    }

    public func lookup(
        query: String,
        scope: SearchScope,
        theme: TheDictTheme = .light,
        fontScale: Float = 1.0
    ) throws -> LookupResult {
        try lookup(query: query, dictId: scope.rawFilter, theme: theme, fontScale: fontScale)
    }

    public func lookup(
        query: String,
        dictId: String? = nil,
        theme: TheDictTheme = .light,
        fontScale: Float = 1.0
    ) throws -> LookupResult {
        let res = try lookupCore(
            query: query,
            dictId: dictId,
            theme: theme,
            fontScale: fontScale,
            extraLemmas: []
        )
        if !res.found {
            let platformLemmas = AppleLemmatizer.lemmas(for: query)
            if !platformLemmas.isEmpty {
                return try lookupCore(
                    query: query,
                    dictId: dictId,
                    theme: theme,
                    fontScale: fontScale,
                    extraLemmas: platformLemmas
                )
            }
        }
        return res
    }

    public func lookup(
        query: String,
        dictId: String? = nil,
        theme: TheDictTheme = .light,
        fontScale: Float = 1.0,
        extraLemmas: [String]
    ) throws -> LookupResult {
        try lookupCore(
            query: query,
            dictId: dictId,
            theme: theme,
            fontScale: fontScale,
            extraLemmas: extraLemmas
        )
    }

    private func lookupCore(
        query: String,
        dictId: String?,
        theme: TheDictTheme,
        fontScale: Float,
        extraLemmas: [String]
    ) throws -> LookupResult {
        let h = handle
        let json: String
        if extraLemmas.isEmpty {
            json = try query.withCString { q in
                try Self.withOptionalCString(dictId) { filter in
                    try Self.callString { err in
                        thedict_lookup_html(h, q, filter, theme.rawValue, fontScale, &err)
                    }
                }
            }
        } else {
            let cStrings = extraLemmas.map { strdup($0) }
            defer { cStrings.forEach { free($0) } }
            let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
            json = try query.withCString { q in
                try Self.withOptionalCString(dictId) { filter in
                    try constPtrs.withUnsafeBufferPointer { buf in
                        try Self.callString { err in
                            thedict_lookup_html_ex(
                                h,
                                q,
                                filter,
                                theme.rawValue,
                                fontScale,
                                buf.baseAddress,
                                buf.count,
                                &err
                            )
                        }
                    }
                }
            }
        }
        return try decode(LookupResult.self, from: json)
    }

    public func renderArticle(
        dictId: String,
        articleId: Int64,
        headword: String,
        theme: TheDictTheme = .light,
        fontScale: Float = 1.0
    ) throws -> LookupResult {
        let h = handle
        let json = try dictId.withCString { id in
            try headword.withCString { hw in
                try Self.callString { err in
                    thedict_render_article_html(h, id, articleId, hw, theme.rawValue, fontScale, &err)
                }
            }
        }
        return try decode(LookupResult.self, from: json)
    }

    // MARK: - Resources

    /// Fetch a binary resource (image, audio, font, stylesheet) stored inside a dictionary.
    /// Returns `nil` if the resource does not exist.
    public func getResource(dictId: String, path: String) throws -> DictionaryResource? {
        try Self.fetchResource(handle: handleBox, dictId: dictId, path: path)
    }

    nonisolated private static func fetchResource(
        handle: HandleBox,
        dictId: String,
        path: String
    ) throws -> DictionaryResource? {
        var dataPtr: UnsafeMutablePointer<UInt8>?
        var dataLen: Int = 0
        var mimePtr: UnsafeMutablePointer<CChar>?
        var errPtr: UnsafeMutablePointer<CChar>?

        let rc = dictId.withCString { id in
            path.withCString { resPath in
                thedict_get_resource(handle.rawValue, id, resPath, &dataPtr, &dataLen, &mimePtr, &errPtr)
            }
        }

        if rc == 1 {
            if let dataPtr { thedict_free_bytes(dataPtr, dataLen) }
            _ = consumeString(mimePtr)
            _ = consumeString(errPtr)
            return nil
        }

        if rc != 0 {
            if let dataPtr { thedict_free_bytes(dataPtr, dataLen) }
            _ = consumeString(mimePtr)
            throw TheDictError(consumeString(errPtr) ?? "Failed to fetch resource '\(path)'")
        }

        defer {
            if let dataPtr {
                thedict_free_bytes(dataPtr, dataLen)
            }
        }
        _ = consumeString(errPtr)
        let mimeType = consumeString(mimePtr) ?? "application/octet-stream"
        let data: Data
        if let dataPtr, dataLen > 0 {
            data = Data(bytes: dataPtr, count: dataLen)
        } else {
            data = Data()
        }
        return DictionaryResource(data: data, mimeType: mimeType)
    }

    // MARK: - History & Bookmarks

    public func addHistory(word: String, dictId: String = "") throws {
        let h = handle
        try word.withCString { w in
            try dictId.withCString { d in
                try Self.callStatus { err in
                    thedict_add_history(h, w, d, &err)
                }
            }
        }
    }

    public func listHistory(
        sort: HistorySortMode = .recent,
        minCount: UInt32 = 0,
        limit: UInt32 = 50
    ) throws -> [HistoryItem] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_history_ex(h, sort.rawValue, minCount, limit, &err)
        }
        return try decode([HistoryItem].self, from: json)
    }

    public func deleteHistoryItem(normKey: String) throws {
        let h = handle
        try normKey.withCString { key in
            try Self.callStatus { err in
                thedict_delete_history_item(h, key, &err)
            }
        }
    }

    public func clearHistory() throws {
        let h = handle
        try Self.callStatus { err in
            thedict_clear_history(h, &err)
        }
    }

    @discardableResult
    public func toggleBookmark(word: String, dictId: String = "", snippet: String = "") throws -> Bool {
        try Self.performToggleBookmark(handle: handleBox, word: word, dictId: dictId, snippet: snippet)
    }

    public func saveBookmark(
        word: String,
        dictId: String = "",
        snippet: String = "",
        note: String = "",
        collection: String = ""
    ) throws {
        let h = handle
        try word.withCString { w in
            try dictId.withCString { d in
                try snippet.withCString { s in
                    try note.withCString { n in
                        try collection.withCString { c in
                            try Self.callStatus { err in
                                thedict_save_bookmark(h, w, d, s, n, c, &err)
                            }
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func performToggleBookmark(
        handle: HandleBox,
        word: String,
        dictId: String,
        snippet: String
    ) throws -> Bool {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = word.withCString { w in
            dictId.withCString { d in
                snippet.withCString { s in
                    thedict_toggle_bookmark(handle.rawValue, w, d, s, &errPtr)
                }
            }
        }
        if rc < 0 {
            throw TheDictError(consumeString(errPtr) ?? "Failed to toggle bookmark")
        }
        return rc != 0
    }

    public func listBookmarks(collection: String? = nil, limit: UInt32 = 200) throws -> [BookmarkItem] {
        let h = handle
        let json: String
        if let collection {
            json = try collection.withCString { col in
                try Self.callString { err in
                    thedict_list_bookmarks_ex(h, col, limit, &err)
                }
            }
        } else {
            json = try Self.callString { err in
                thedict_list_bookmarks_ex(h, nil, limit, &err)
            }
        }
        return try decode([BookmarkItem].self, from: json)
    }

    public func listBookmarkCollections() throws -> [BookmarkCollectionInfo] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_bookmark_collections(h, &err)
        }
        return try decode([BookmarkCollectionInfo].self, from: json)
    }

    // MARK: - Cross-Device Sync

    public func exportSyncStateJSON(since: Int64 = 0) throws -> String {
        let h = handle
        return try Self.callString { err in
            thedict_export_sync_state(h, since, &err)
        }
    }

    public func exportSyncState(since: Int64 = 0) throws -> SyncPayload {
        let json = try exportSyncStateJSON(since: since)
        return try decode(SyncPayload.self, from: json)
    }

    public func mergeSyncStateJSON(_ json: String) throws -> SyncMergeSummary {
        let h = handle
        let res = try json.withCString { cJson in
            try Self.callString { err in
                thedict_merge_sync_state(h, cJson, &err)
            }
        }
        return try decode(SyncMergeSummary.self, from: res)
    }

    public func mergeSyncState(_ payload: SyncPayload) throws -> SyncMergeSummary {
        let data = try encoder.encode(payload)
        guard let json = String(data: data, encoding: .utf8) else {
            throw TheDictError("Failed to encode sync payload as UTF-8")
        }
        return try mergeSyncStateJSON(json)
    }

    // MARK: - FFI Helpers

    nonisolated private static func callString(_ body: (inout UnsafeMutablePointer<CChar>?) -> UnsafeMutablePointer<CChar>?) throws -> String {
        var errPtr: UnsafeMutablePointer<CChar>?
        guard let resPtr = body(&errPtr) else {
            throw TheDictError(consumeString(errPtr) ?? "Unknown libthedict error")
        }
        return consumeString(resPtr) ?? ""
    }

    nonisolated private static func callStatus(_ body: (inout UnsafeMutablePointer<CChar>?) -> Int32) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = body(&errPtr)
        if rc != 0 {
            throw TheDictError(consumeString(errPtr) ?? "libthedict returned status \(rc)")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard let data = json.data(using: .utf8) else {
            throw TheDictError("Invalid UTF-8 returned from libthedict")
        }
        return try decoder.decode(type, from: data)
    }

    nonisolated private static func consumeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        defer { thedict_free_string(ptr) }
        return String(cString: ptr)
    }

    nonisolated private static func withOptionalCString<R>(_ str: String?, _ body: (UnsafePointer<CChar>?) throws -> R) rethrows -> R {
        if let str {
            return try str.withCString { try body($0) }
        }
        return try body(nil)
    }
}
