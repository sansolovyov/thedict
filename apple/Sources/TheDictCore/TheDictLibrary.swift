import Foundation
import CTheDict

/// Thread-safe Swift actor wrapping the Zig `libthedict` C ABI.
public actor TheDictLibrary {
    private struct HandleBox: @unchecked Sendable {
        let rawValue: OpaquePointer
    }

    private let handleBox: HandleBox
    private let decoder = JSONDecoder()

    private var handle: OpaquePointer { handleBox.rawValue }

    public init(dataDirectory: URL) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        guard let ptr = dataDirectory.path.withCString({ cPath in
            thedict_open(cPath, &errPtr)
        }) else {
            let msg = Self.consumeString(errPtr) ?? "Failed to open dictionary library"
            throw TheDictError(msg)
        }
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

    // MARK: - Search & Lookup

    public func search(query: String, dictId: String? = nil, limit: UInt32 = 40) throws -> [SearchHit] {
        let h = handle
        let json = try query.withCString { q in
            try Self.withOptionalCString(dictId) { filter in
                try Self.callString { err in
                    thedict_search(h, q, filter, limit, &err)
                }
            }
        }
        return try decode([SearchHit].self, from: json)
    }

    public func lookup(
        query: String,
        dictId: String? = nil,
        theme: TheDictTheme = .light,
        fontScale: Float = 1.0
    ) throws -> LookupResult {
        let h = handle
        let json = try query.withCString { q in
            try Self.withOptionalCString(dictId) { filter in
                try Self.callString { err in
                    thedict_lookup_html(h, q, filter, theme.rawValue, fontScale, &err)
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

    public func listHistory(limit: UInt32 = 50) throws -> [HistoryItem] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_history(h, limit, &err)
        }
        return try decode([HistoryItem].self, from: json)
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

    public func listBookmarks(limit: UInt32 = 200) throws -> [BookmarkItem] {
        let h = handle
        let json = try Self.callString { err in
            thedict_list_bookmarks(h, limit, &err)
        }
        return try decode([BookmarkItem].self, from: json)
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
