import Foundation
import SwiftUI
import TheDictCore

@MainActor
@Observable
public final class DictionaryStore {
    public private(set) var dictionaries: [DictionaryInfo] = []
    public private(set) var searchHits: [SearchHit] = []
    public private(set) var history: [HistoryItem] = []
    public private(set) var bookmarks: [BookmarkItem] = []
    public private(set) var currentLookup: LookupResult?
    public private(set) var backStack: [String] = []
    public private(set) var isImporting = false
    public var errorMessage: String?

    public var query: String = ""
    /// `nil` means "All enabled dictionaries" (like macOS Dictionary.app's All tab).
    public var selectedDictId: String? = nil
    public var theme: TheDictTheme = .light
    public var fontScale: Float = 1.0

    private let library: TheDictLibrary
    private var searchTask: Task<Void, Never>?

    public init(library: TheDictLibrary) {
        self.library = library
    }

    public func loadInitialState() async {
        do {
            dictionaries = try await library.listDictionaries()
            history = try await library.listHistory(limit: 50)
            bookmarks = try await library.listBookmarks(limit: 200)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateQuery(_ newQuery: String) {
        query = newQuery
        searchTask?.cancel()

        let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            searchHits = []
            return
        }

        let dictFilter = selectedDictId
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            do {
                let hits = try await library.search(query: trimmed, dictId: dictFilter, limit: 40)
                guard !Task.isCancelled else { return }
                self.searchHits = hits
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func selectDictionaryFilter(_ dictId: String?) async {
        selectedDictId = dictId
        if let active = currentLookup?.query, !active.isEmpty {
            await openWord(active, pushHistory: false)
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateQuery(query)
        }
    }

    public func openWord(_ word: String, pushHistory: Bool = true) async {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if pushHistory, let prev = currentLookup?.query, prev.caseInsensitiveCompare(trimmed) != .orderedSame {
            backStack.append(prev)
        }

        do {
            let res = try await library.lookup(
                query: trimmed,
                dictId: selectedDictId,
                theme: theme,
                fontScale: fontScale
            )
            currentLookup = res
            if res.found {
                try? await library.addHistory(word: trimmed, dictId: selectedDictId ?? "")
                history = (try? await library.listHistory(limit: 50)) ?? history
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func openHit(_ hit: SearchHit) async {
        if let prev = currentLookup?.query, prev.caseInsensitiveCompare(hit.word) != .orderedSame {
            backStack.append(prev)
        }
        do {
            // In "All" mode, show matching entries across all enabled dictionaries (like Dictionary.app);
            // when filtered to a single dictionary, render the exact tapped article.
            let res: LookupResult
            if selectedDictId == nil {
                res = try await library.lookup(
                    query: hit.word,
                    dictId: nil,
                    theme: theme,
                    fontScale: fontScale
                )
            } else {
                res = try await library.renderArticle(
                    dictId: hit.dictId,
                    articleId: hit.articleId,
                    headword: hit.word,
                    theme: theme,
                    fontScale: fontScale
                )
            }
            currentLookup = res
            try? await library.addHistory(word: hit.word, dictId: hit.dictId)
            history = (try? await library.listHistory(limit: 50)) ?? history
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func navigateBack() async {
        guard let prev = backStack.popLast() else {
            currentLookup = nil
            return
        }
        await openWord(prev, pushHistory: false)
    }

    public func closeArticle() {
        currentLookup = nil
        backStack.removeAll()
    }

    public func rerenderCurrent() async {
        guard let active = currentLookup?.query else { return }
        await openWord(active, pushHistory: false)
    }

    public func toggleCurrentBookmark() async {
        guard let lookup = currentLookup, let first = lookup.entries.first else { return }
        do {
            _ = try await library.toggleBookmark(
                word: first.headword,
                dictId: first.dictId,
                snippet: first.snippet
            )
            bookmarks = try await library.listBookmarks(limit: 200)
            await rerenderCurrent()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func importFile(url: URL) async {
        isImporting = true
        defer { isImporting = false }
        let ext = url.pathExtension.lowercased()
        do {
            switch ext {
            case "mdx":
                _ = try await library.importMdict(mdxURL: url)
            case "slob":
                _ = try await library.importSlob(url: url)
            case "thedict", "db", "sqlite":
                _ = try await library.attachDictionary(url: url)
            default:
                throw TheDictError("Unsupported file format: .\(ext)")
            }
            dictionaries = try await library.listDictionaries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDictionaryEnabled(_ dict: DictionaryInfo, enabled: Bool) async {
        do {
            try await library.setEnabled(enabled, dictId: dict.id)
            dictionaries = try await library.listDictionaries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDictionaryCssMode(_ dict: DictionaryInfo, mode: TheDictCssMode) async {
        do {
            try await library.setCssMode(mode, dictId: dict.id)
            dictionaries = try await library.listDictionaries()
            await rerenderCurrent()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func moveDictionaries(from offsets: IndexSet, to destination: Int) async {
        var reordered = dictionaries
        reordered.move(fromOffsets: offsets, toOffset: destination)
        dictionaries = reordered
        do {
            try await library.setOrder(reordered.map(\.id))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeDictionary(_ dict: DictionaryInfo) async {
        do {
            try await library.removeDictionary(dictId: dict.id, deleteFile: true)
            dictionaries = try await library.listDictionaries()
            if selectedDictId == dict.id { selectedDictId = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearHistory() async {
        try? await library.clearHistory()
        history = []
    }
}
