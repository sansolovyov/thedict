import Foundation
import SwiftUI
import TheDictCore

@MainActor
@Observable
public final class DictionaryStore {
    public private(set) var dictionaries: [DictionaryInfo] = []
    public private(set) var groups: [DictionaryGroup] = []
    public private(set) var searchHits: [SearchHit] = []
    public private(set) var history: [HistoryItem] = []
    public private(set) var bookmarks: [BookmarkItem] = []
    public private(set) var currentLookup: LookupResult?
    public private(set) var collapsedDictIds: Set<String> = []
    public private(set) var backStack: [String] = []
    public private(set) var isImporting = false
    public private(set) var isAutoFullTextFallback = false
    public private(set) var isBuildingFullTextIndex = false
    public private(set) var indexingProgress: FullTextIndexingProgress?
    public var errorMessage: String?

    public var query: String = ""
    public var searchMode: SearchMode = .headwords
    /// Active search/lookup scope (`all`, a `group`, or a single `dictionary`), persisted across launches.
    public var selectedScope: SearchScope {
        didSet {
            if let raw = selectedScope.rawFilter {
                userDefaults.set(raw, forKey: Self.selectedScopeKey)
            } else {
                userDefaults.removeObject(forKey: Self.selectedScopeKey)
            }
        }
    }

    /// Compatibility accessor for single-dictionary filtering (`nil` for `.all` or `.group`).
    public var selectedDictId: String? {
        get { selectedScope.dictId }
        set { selectedScope = newValue.map(SearchScope.dictionary) ?? .all }
    }
    public var themePreference: ThemePreference {
        didSet {
            userDefaults.set(themePreference.rawValue, forKey: Self.themePreferenceKey)
        }
    }
    public var systemColorScheme: ColorScheme = .light
    public var fontScale: Float {
        didSet {
            userDefaults.set(fontScale, forKey: Self.fontScaleKey)
        }
    }

    /// Effective rendering theme resolved against `systemColorScheme` when `themePreference == .auto`.
    public var effectiveTheme: TheDictTheme {
        themePreference.resolvedTheme(isDark: systemColorScheme == .dark)
    }

    /// Compatibility accessor for the resolved theme.
    public var theme: TheDictTheme {
        get { effectiveTheme }
        set {
            switch newValue {
            case .light: themePreference = .light
            case .dark: themePreference = .dark
            case .sepia: themePreference = .sepia
            }
        }
    }

    public let library: TheDictLibrary
    private let userDefaults: UserDefaults
    private var searchTask: Task<Void, Never>?
    private var indexingTask: Task<Void, Never>?

    private static let themePreferenceKey = "thedict.themePreference"
    private static let fontScaleKey = "thedict.fontScale"
    private static let selectedScopeKey = "thedict.selectedScope"

    public init(library: TheDictLibrary, userDefaults: UserDefaults = .standard) {
        self.library = library
        self.userDefaults = userDefaults
        self.selectedScope = SearchScope(rawFilter: userDefaults.string(forKey: Self.selectedScopeKey))
        if let rawPref = userDefaults.string(forKey: Self.themePreferenceKey),
           let pref = ThemePreference(rawValue: rawPref) {
            self.themePreference = pref
        } else {
            self.themePreference = .auto
        }
        let savedScale = userDefaults.float(forKey: Self.fontScaleKey)
        self.fontScale = (savedScale >= 0.7 && savedScale <= 2.2) ? savedScale : 1.0
    }

    public func updateSystemColorScheme(_ colorScheme: ColorScheme) async {
        guard systemColorScheme != colorScheme else { return }
        systemColorScheme = colorScheme
        if themePreference == .auto, currentLookup != nil {
            await rerenderCurrent()
        }
    }

    public func loadInitialState() async {
        do {
            dictionaries = try await library.listDictionaries()
            groups = try await library.listGroups()
            history = try await library.listHistory(limit: 50)
            bookmarks = try await library.listBookmarks(limit: 200)
            validateSelectedScope()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func validateSelectedScope() {
        switch selectedScope {
        case .all:
            break
        case .group(let id):
            if !groups.contains(where: { $0.id == id }) {
                selectedScope = .all
            }
        case .dictionary(let id):
            if !dictionaries.contains(where: { $0.id == id }) {
                selectedScope = .all
            }
        }
    }

    public static func isWildcardQuery(_ text: String) -> Bool {
        text.contains("*") || text.contains("?")
    }

    public func setSearchMode(_ mode: SearchMode) {
        guard searchMode != mode else { return }
        searchMode = mode
        isAutoFullTextFallback = false
        updateQuery(query)
    }

    private func targetDictionaries(for dictFilter: String?) -> [DictionaryInfo] {
        if let dictFilter, !dictFilter.isEmpty {
            return dictionaries.filter { $0.id == dictFilter }
        }
        return dictionaries.filter(\.enabled)
    }

    private func needsFullTextIndex(for dictFilter: String?) -> Bool {
        targetDictionaries(for: dictFilter).contains { !$0.hasBodyFts }
    }

    private func ensureFullTextIndexBuilt(dictFilter: String?) async {
        guard needsFullTextIndex(for: dictFilter) else { return }
        if let existing = indexingTask {
            await existing.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            self.isBuildingFullTextIndex = true
            self.indexingProgress = FullTextIndexingProgress(current: 0, total: 0, dictId: dictFilter ?? "")
            defer {
                self.isBuildingFullTextIndex = false
                self.indexingProgress = nil
                self.indexingTask = nil
            }
            do {
                try await self.library.buildFullTextIndex(dictId: dictFilter) { [weak self] prog in
                    Task { @MainActor [weak self] in
                        self?.indexingProgress = prog
                    }
                }
                self.dictionaries = try await self.library.listDictionaries()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
        indexingTask = task
        await task.value
    }

    public func updateQuery(_ newQuery: String) {
        query = newQuery
        searchTask?.cancel()

        let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            searchHits = []
            isAutoFullTextFallback = false
            return
        }

        let scope = selectedScope
        let dictFilter = scope.rawFilter
        let mode = searchMode

        if mode == .fullText {
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await self.ensureFullTextIndexBuilt(dictFilter: dictFilter)
                guard !Task.isCancelled else { return }
                let latest = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !latest.isEmpty else { return }
                do {
                    let hits = try await library.searchFullText(query: latest, dictId: self.selectedScope.rawFilter, limit: 40)
                    guard !Task.isCancelled else { return }
                    self.isAutoFullTextFallback = false
                    self.searchHits = hits
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
            return
        }
        let delayMs = Self.isWildcardQuery(trimmed) ? 90 : 35
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            do {
                let hits = try await library.search(query: trimmed, scope: scope, limit: 40)
                guard !Task.isCancelled else { return }
                if !hits.isEmpty || Self.isWildcardQuery(trimmed) || trimmed.count < 2 || self.targetDictionaries(for: dictFilter).isEmpty {
                    self.isAutoFullTextFallback = false
                    self.searchHits = hits
                    return
                }

                // Automatic on-demand full-text fallback when headwords yield 0 matches
                self.searchHits = []
                await self.ensureFullTextIndexBuilt(dictFilter: dictFilter)
                guard !Task.isCancelled else { return }
                let latest = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !latest.isEmpty, latest.count >= 2, !Self.isWildcardQuery(latest) else { return }
                let bodyHits = try await library.searchFullText(query: latest, dictId: self.selectedDictId, limit: 40)
                guard !Task.isCancelled else { return }
                self.isAutoFullTextFallback = !bodyHits.isEmpty
                self.searchHits = bodyHits
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func submitQuery() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if searchMode == .fullText || Self.isWildcardQuery(trimmed) || isAutoFullTextFallback {
            if let first = searchHits.first {
                await openHit(first)
            }
            return
        }
        await openWord(trimmed)
    }

    public func selectScope(_ scope: SearchScope) async {
        selectedScope = scope
        if let active = currentLookup?.query, !active.isEmpty {
            await openWord(active, pushHistory: false)
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateQuery(query)
        }
    }

    public func selectDictionaryFilter(_ dictId: String?) async {
        await selectScope(dictId.map(SearchScope.dictionary) ?? .all)
    }

    public func openWord(_ word: String, pushHistory: Bool = true) async {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let isSameWord = currentLookup?.query.caseInsensitiveCompare(trimmed) == .orderedSame
        if pushHistory, let prev = currentLookup?.query, !isSameWord {
            backStack.append(prev)
        }
        if !isSameWord {
            collapsedDictIds.removeAll()
        }

        do {
            let res = try await library.lookup(
                query: trimmed,
                scope: selectedScope,
                theme: effectiveTheme,
                fontScale: fontScale
            )
            currentLookup = res
            if res.found {
                let historyWord = res.resolvedLemmas.isEmpty ? trimmed : (res.entries.first?.headword ?? trimmed)
                try? await library.addHistory(word: historyWord, dictId: selectedScope.dictId ?? "")
                history = (try? await library.listHistory(limit: 50)) ?? history
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func openHit(_ hit: SearchHit) async {
        let isSameWord = currentLookup?.query.caseInsensitiveCompare(hit.word) == .orderedSame
        if let prev = currentLookup?.query, !isSameWord {
            backStack.append(prev)
        }
        if !isSameWord {
            collapsedDictIds.removeAll()
        }
        do {
            // In "All" or Group mode, show matching entries across all dictionaries in scope;
            // when filtered to a single dictionary or opening a body-text match, render the exact tapped article.
            let res: LookupResult
            if !selectedScope.isSingleDictionary && !hit.isBodyMatch {
                res = try await library.lookup(
                    query: hit.word,
                    scope: selectedScope,
                    theme: effectiveTheme,
                    fontScale: fontScale
                )
            } else {
                res = try await library.renderArticle(
                    dictId: hit.dictId,
                    articleId: hit.articleId,
                    headword: hit.word,
                    theme: effectiveTheme,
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
            collapsedDictIds.removeAll()
            return
        }
        await openWord(prev, pushHistory: false)
    }

    public func closeArticle() {
        currentLookup = nil
        collapsedDictIds.removeAll()
        backStack.removeAll()
    }

    public func setDictionaryCollapsed(_ dictId: String, collapsed: Bool) {
        if collapsed {
            collapsedDictIds.insert(dictId)
        } else {
            collapsedDictIds.remove(dictId)
        }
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

        do {
            if Self.isDirectory(url) {
                try await importDirectoryContents(url)
            } else {
                try await importSingleFile(url)
            }
            dictionaries = try await library.listDictionaries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func importFolder(url: URL) async {
        await importFile(url: url)
    }

    private func importSingleFile(_ url: URL) async throws {
        let nameLower = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if nameLower.hasSuffix(".dsl.dz") || ext == "dsl" {
            _ = try await library.importDsl(url: url)
            return
        }
        switch ext {
        case "mdx":
            _ = try await library.importMdict(mdxURL: url)
        case "ifo":
            _ = try await library.importStardict(ifoURL: url)
        case "slob":
            _ = try await library.importSlob(url: url)
        case "thedict", "db", "sqlite":
            _ = try await library.attachDictionary(url: url)
        case "lemma":
            _ = try await library.attachLemmaPack(url: url)
        default:
            throw TheDictError(
                "Unsupported file format: .\(ext). Supported: .mdx, .ifo, .dsl, .dsl.dz, .slob, .thedict, .lemma, or a dictionary folder."
            )
        }
    }

    private func importDirectoryContents(_ folderURL: URL) async throws {
        let discovered = try Self.discoverDictionaryFiles(in: folderURL)
        guard !discovered.isEmpty else {
            throw TheDictError(
                "No supported dictionary files (.mdx, .ifo, .dsl, .dsl.dz, .slob, .thedict) found in \"\(folderURL.lastPathComponent)\"."
            )
        }

        var failures: [String] = []
        for fileURL in discovered {
            do {
                try await importSingleFile(fileURL)
            } catch {
                failures.append("\(fileURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if !failures.isEmpty {
            throw TheDictError(failures.joined(separator: "\n"))
        }
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
           let isDir = values.isDirectory {
            return isDir
        }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    nonisolated private static func discoverDictionaryFiles(in folderURL: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw TheDictError("Unable to read folder \"\(folderURL.lastPathComponent)\".")
        }

        let supportedExtensions: Set<String> = ["mdx", "ifo", "slob", "thedict"]
        var found: [URL] = []
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let nameLower = fileURL.lastPathComponent.lowercased()
            if nameLower.hasSuffix("_abrv.dsl") || nameLower.hasSuffix("_abrv.dsl.dz") {
                continue
            }
            if nameLower.hasSuffix(".dsl.dz") ||
                fileURL.pathExtension.lowercased() == "dsl" ||
                supportedExtensions.contains(fileURL.pathExtension.lowercased())
            {
                found.append(fileURL)
            }
        }
        return found.sorted { $0.path < $1.path }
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
            groups = try await library.listGroups()
            if selectedScope == .dictionary(dict.id) {
                await selectScope(.all)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func saveGroup(
        id: String? = nil,
        name: String,
        icon: String = "",
        dictIds: [String]
    ) async -> DictionaryGroup? {
        do {
            let saved = try await library.saveGroup(id: id, name: name, icon: icon, dictIds: dictIds)
            groups = try await library.listGroups()
            if selectedScope == .group(saved.id) {
                await selectScope(selectedScope)
            }
            return saved
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func deleteGroup(_ group: DictionaryGroup) async {
        do {
            try await library.deleteGroup(id: group.id)
            groups = try await library.listGroups()
            if selectedScope == .group(group.id) {
                await selectScope(.all)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func moveGroups(from offsets: IndexSet, to destination: Int) async {
        var reordered = groups
        reordered.move(fromOffsets: offsets, toOffset: destination)
        groups = reordered
        do {
            try await library.setGroupOrder(reordered.map(\.id))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func dropFullTextIndex(_ dict: DictionaryInfo) async {
        do {
            try await library.dropFullTextIndex(dictId: dict.id)
            dictionaries = try await library.listDictionaries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearHistory() async {
        try? await library.clearHistory()
        history = []
    }
}
