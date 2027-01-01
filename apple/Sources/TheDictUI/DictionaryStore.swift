import Foundation
import SwiftUI
import TheDictCore

@MainActor
@Observable
public final class DictionaryStore {
    public private(set) var dictionaries: [DictionaryInfo] = []
    public private(set) var groups: [DictionaryGroup] = []
    public private(set) var wordOfTheDay: WordOfTheDay?
    public private(set) var searchHits: [SearchHit] = []
    public private(set) var history: [HistoryItem] = []
    public private(set) var bookmarks: [BookmarkItem] = []
    public private(set) var bookmarkCollections: [BookmarkCollectionInfo] = []
    public private(set) var currentLookup: LookupResult?
    public private(set) var collapsedDictIds: Set<String> = []
    public private(set) var backStack: [String] = []
    public private(set) var isImporting = false
    public private(set) var isAutoFullTextFallback = false
    public private(set) var isBuildingFullTextIndex = false
    public private(set) var indexingProgress: FullTextIndexingProgress?
    public private(set) var syncStatus: SyncStatus = .disabled
    public private(set) var activeDownloads: [String: ActiveDownload] = [:]
    /// Maps catalog item IDs to the imported `DictionaryInfo.id` values.
    private var installedCatalogDictIds: [String: [String]] = [:]
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    /// Temporary scope override applied by a deep link (e.g. `thedict://lookup?word=...&dict=...`).
    /// Does not overwrite the user's persisted `selectedScope`.
    public private(set) var temporaryScopeOverride: SearchScope?
    public var errorMessage: String?

    public var query: String = ""
    public var searchMode: SearchMode = .headwords
    public var historySortMode: HistorySortMode = .recent
    /// `nil` = all bookmarks, `""` = uncategorized, non-empty = specific collection.
    public var selectedBookmarkCollection: String? = nil
    public var syncProvider: SyncProvider {
        didSet {
            userDefaults.set(syncProvider.rawValue, forKey: Self.syncProviderKey)
        }
    }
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

    /// Effective scope for the currently displayed lookup (temporary deep-link override takes precedence).
    public var effectiveLookupScope: SearchScope {
        temporaryScopeOverride ?? selectedScope
    }

    /// iOS clipboard auto-detection mode when returning to foreground.
    public var clipboardAutoLookupMode: ClipboardAutoLookupMode {
        didSet {
            userDefaults.set(clipboardAutoLookupMode.rawValue, forKey: Self.clipboardAutoLookupModeKey)
        }
    }

    /// Tracks whether the user has already seen the iOS paste-permission onboarding guide.
    public var hasSeenClipboardOnboarding: Bool {
        didSet {
            userDefaults.set(hasSeenClipboardOnboarding, forKey: Self.hasSeenClipboardOnboardingKey)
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
    public let syncCoordinator: SyncCoordinator
    public let pronunciation: PronunciationAudioService
    private let userDefaults: UserDefaults
    private var searchTask: Task<Void, Never>?
    private var indexingTask: Task<Void, Never>?
    private var hasLoadedInitialState = false

    private static let themePreferenceKey = "thedict.themePreference"
    private static let fontScaleKey = "thedict.fontScale"
    private static let selectedScopeKey = "thedict.selectedScope"
    private static let clipboardAutoLookupModeKey = "thedict.clipboardAutoLookupMode"
    private static let hasSeenClipboardOnboardingKey = "thedict.hasSeenClipboardOnboarding"
    private static let syncProviderKey = "thedict.syncProvider"
    private static let installedCatalogMapKey = "thedict.installedCatalogMap"
    private static let wotdDateKey = "thedict.wotdDateKey"
    private static let wotdNonceKey = "thedict.wotdNonce"

    public init(
        library: TheDictLibrary,
        userDefaults: UserDefaults = .standard,
        syncCoordinator: SyncCoordinator? = nil
    ) {
        self.library = library
        self.syncCoordinator = syncCoordinator ?? SyncCoordinator(library: library)
        self.pronunciation = PronunciationAudioService(library: library, userDefaults: userDefaults)
        self.userDefaults = userDefaults
        self.selectedScope = SearchScope(rawFilter: userDefaults.string(forKey: Self.selectedScopeKey))
        if let rawSync = userDefaults.string(forKey: Self.syncProviderKey),
           let provider = SyncProvider(rawValue: rawSync) {
            self.syncProvider = provider
        } else {
            self.syncProvider = .off
        }
        if let rawClip = userDefaults.string(forKey: Self.clipboardAutoLookupModeKey),
           let clipMode = ClipboardAutoLookupMode(rawValue: rawClip) {
            self.clipboardAutoLookupMode = clipMode
        } else {
            self.clipboardAutoLookupMode = .off
        }
        self.hasSeenClipboardOnboarding = userDefaults.bool(forKey: Self.hasSeenClipboardOnboardingKey)
        if let rawPref = userDefaults.string(forKey: Self.themePreferenceKey),
           let pref = ThemePreference(rawValue: rawPref) {
            self.themePreference = pref
        } else {
            self.themePreference = .auto
        }
        let savedScale = userDefaults.float(forKey: Self.fontScaleKey)
        self.fontScale = (savedScale >= 0.7 && savedScale <= 2.2) ? savedScale : 1.0
        if let rawMap = userDefaults.dictionary(forKey: Self.installedCatalogMapKey) as? [String: [String]] {
            self.installedCatalogDictIds = rawMap
        }
    }

    public func updateSystemColorScheme(_ colorScheme: ColorScheme) async {
        guard systemColorScheme != colorScheme else { return }
        systemColorScheme = colorScheme
        if themePreference == .auto, currentLookup != nil {
            await rerenderCurrent()
        }
    }

    public func ensureInitialStateLoaded() async {
        guard !hasLoadedInitialState else { return }
        await loadInitialState()
    }

    public func loadInitialState() async {
        hasLoadedInitialState = true
        do {
            dictionaries = try await library.listDictionaries()
            groups = try await library.listGroups()
            await reloadHistory()
            await reloadBookmarks()
            validateSelectedScope()
            await loadWordOfTheDay()
            await configureSync(provider: syncProvider)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func reloadHistory() async {
        if let items = try? await library.listHistory(sort: historySortMode, minCount: 0, limit: 100) {
            history = items
        }
    }

    public func setHistorySortMode(_ mode: HistorySortMode) async {
        guard historySortMode != mode else { return }
        historySortMode = mode
        await reloadHistory()
    }

    public func deleteHistoryItem(_ item: HistoryItem) async {
        do {
            try await library.deleteHistoryItem(normKey: item.normKey)
            await reloadHistory()
            await syncCoordinator.notifyLocalChanges()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func reloadBookmarks() async {
        if let cols = try? await library.listBookmarkCollections() {
            bookmarkCollections = cols
            if let selected = selectedBookmarkCollection,
               !selected.isEmpty,
               !cols.contains(where: { $0.name == selected }) {
                selectedBookmarkCollection = nil
            }
        }
        if let items = try? await library.listBookmarks(collection: selectedBookmarkCollection, limit: 200) {
            bookmarks = items
        }
    }

    public func selectBookmarkCollection(_ collection: String?) async {
        selectedBookmarkCollection = collection
        await reloadBookmarks()
    }

    public func saveBookmark(
        word: String,
        dictId: String,
        snippet: String,
        note: String,
        collection: String
    ) async {
        do {
            try await library.saveBookmark(
                word: word,
                dictId: dictId,
                snippet: snippet,
                note: note,
                collection: collection
            )
            await reloadBookmarks()
            await syncCoordinator.notifyLocalChanges()
            if currentLookup != nil {
                await rerenderCurrent()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteBookmark(_ item: BookmarkItem) async {
        do {
            _ = try await library.toggleBookmark(word: item.word, dictId: item.dictId, snippet: item.snippet)
            await reloadBookmarks()
            await syncCoordinator.notifyLocalChanges()
            if currentLookup != nil {
                await rerenderCurrent()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func configureSync(provider: SyncProvider) async {
        syncProvider = provider
        syncStatus = await syncCoordinator.configure(provider: provider) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reloadSyncedData()
            }
        }
    }

    public func syncNow() async {
        syncStatus = .syncing
        syncStatus = await syncCoordinator.syncNow()
        await reloadSyncedData()
    }

    public func reloadSyncedData() async {
        if let updatedGroups = try? await library.listGroups() {
            groups = updatedGroups
            validateSelectedScope()
        }
        await reloadHistory()
        await reloadBookmarks()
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

    // MARK: - Word of the Day

    private static func todayDateString() -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func stableWordOfTheDaySeed(dateKey: String, nonce: UInt64) -> UInt64 {
        let input = "\(dateKey):\(nonce)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    private func syncedWordOfTheDayDateAndNonce() -> (dateKey: String, nonce: UInt64) {
        let today = Self.todayDateString()
        if userDefaults.string(forKey: Self.wotdDateKey) != today {
            userDefaults.set(today, forKey: Self.wotdDateKey)
            userDefaults.set(Int64(0), forKey: Self.wotdNonceKey)
            return (today, 0)
        }
        let stored = userDefaults.object(forKey: Self.wotdNonceKey) as? NSNumber
        let nonce = UInt64(bitPattern: stored?.int64Value ?? 0)
        return (today, nonce)
    }

    private func totalEntriesInCurrentScope() -> Int64 {
        switch selectedScope {
        case .all:
            return dictionaries.filter(\.enabled).reduce(0) { $0 + $1.entryCount }
        case .dictionary(let id):
            return dictionaries.first(where: { $0.id == id })?.entryCount ?? 0
        case .group(let gid):
            guard let group = groups.first(where: { $0.id == gid }) else { return 0 }
            let idSet = Set(group.dictIds)
            return dictionaries.filter { idSet.contains($0.id) }.reduce(0) { $0 + $1.entryCount }
        }
    }

    public func loadWordOfTheDay() async {
        let (today, nonce) = syncedWordOfTheDayDateAndNonce()
        let seed = Self.stableWordOfTheDaySeed(dateKey: today, nonce: nonce)
        wordOfTheDay = try? await library.randomEntry(scope: selectedScope, seed: seed)
    }

    public func refreshWordOfTheDay() async {
        let previous = wordOfTheDay
        let synced = syncedWordOfTheDayDateAndNonce()
        let today = synced.dateKey
        var nonce = synced.nonce &+ 1
        userDefaults.set(today, forKey: Self.wotdDateKey)
        userDefaults.set(Int64(bitPattern: nonce), forKey: Self.wotdNonceKey)

        var next = try? await library.randomEntry(
            scope: selectedScope,
            seed: Self.stableWordOfTheDaySeed(dateKey: today, nonce: nonce)
        )

        if let prev = previous,
           let candidate = next,
           candidate.normKey == prev.normKey && candidate.dictId == prev.dictId,
           totalEntriesInCurrentScope() > 1 {
            nonce &+= 1
            userDefaults.set(Int64(bitPattern: nonce), forKey: Self.wotdNonceKey)
            next = try? await library.randomEntry(
                scope: selectedScope,
                seed: Self.stableWordOfTheDaySeed(dateKey: today, nonce: nonce)
            )
        }

        wordOfTheDay = next
    }

    public func openWordOfTheDay() async {
        guard let wotd = wordOfTheDay else { return }
        if selectedScope.isSingleDictionary {
            let isSameWord = currentLookup?.query.caseInsensitiveCompare(wotd.word) == .orderedSame
            if let prev = currentLookup?.query, !isSameWord {
                backStack.append(prev)
            }
            if !isSameWord {
                collapsedDictIds.removeAll()
            }
            do {
                let res = try await library.renderArticle(
                    dictId: wotd.dictId,
                    articleId: wotd.articleId,
                    headword: wotd.word,
                    theme: effectiveTheme,
                    fontScale: fontScale
                )
                currentLookup = res
                try? await library.addHistory(word: wotd.word, dictId: wotd.dictId)
                await reloadHistory()
                await syncCoordinator.notifyLocalChanges()
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            await openWord(wotd.word)
        }
    }

    public func selectScope(_ scope: SearchScope) async {
        temporaryScopeOverride = nil
        selectedScope = scope
        await loadWordOfTheDay()
        if let active = currentLookup?.query, !active.isEmpty {
            await openWord(active, pushHistory: false)
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateQuery(query)
        }
    }

    public func clearTemporaryScopeOverride() async {
        guard temporaryScopeOverride != nil else { return }
        temporaryScopeOverride = nil
        if let active = currentLookup?.query, !active.isEmpty {
            await openWord(active, pushHistory: false)
        }
    }

    public func selectDictionaryFilter(_ dictId: String?) async {
        await selectScope(dictId.map(SearchScope.dictionary) ?? .all)
    }

    public func openWord(
        _ word: String,
        pushHistory: Bool = true,
        scopeOverride: SearchScope? = nil
    ) async {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let scopeOverride {
            temporaryScopeOverride = scopeOverride
        } else if pushHistory {
            temporaryScopeOverride = nil
        }

        let effectiveScope = temporaryScopeOverride ?? selectedScope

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
                scope: effectiveScope,
                theme: effectiveTheme,
                fontScale: fontScale
            )
            currentLookup = res
            if res.found && pushHistory {
                let historyWord = res.resolvedLemmas.isEmpty ? trimmed : (res.entries.first?.headword ?? trimmed)
                try? await library.addHistory(word: historyWord, dictId: effectiveScope.dictId ?? "")
                await reloadHistory()
                await syncCoordinator.notifyLocalChanges()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Resolve a `scope` or `dict` parameter from a `thedict://` deep link against loaded dictionaries/groups.
    public func resolveDeepLinkScope(scopeFilter: String?, dictFilter: String?) -> SearchScope? {
        if let scopeFilter, !scopeFilter.isEmpty {
            if scopeFilter.caseInsensitiveCompare("all") == .orderedSame {
                return .all
            }
            if scopeFilter.lowercased().hasPrefix("group:") {
                let rawGroup = String(scopeFilter.dropFirst("group:".count))
                if let group = groups.first(where: { $0.id == rawGroup }) ??
                    groups.first(where: { $0.name.caseInsensitiveCompare(rawGroup) == .orderedSame }) {
                    return .group(group.id)
                }
                return nil
            }
            if let dict = matchDictionary(identifierOrTitle: scopeFilter) {
                return .dictionary(dict.id)
            }
            return nil
        }

        if let dictFilter, !dictFilter.isEmpty {
            if dictFilter.caseInsensitiveCompare("all") == .orderedSame {
                return .all
            }
            if let dict = matchDictionary(identifierOrTitle: dictFilter) {
                return .dictionary(dict.id)
            }
        }
        return nil
    }

    private func matchDictionary(identifierOrTitle query: String) -> DictionaryInfo? {
        if let exactId = dictionaries.first(where: { $0.id == query }) {
            return exactId
        }
        if let shortMatch = dictionaries.first(where: { $0.shortTitle.caseInsensitiveCompare(query) == .orderedSame }) {
            return shortMatch
        }
        return dictionaries.first(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame })
    }

    /// Handle an incoming `thedict://` URL or macOS Service lookup request.
    public func handleDeepLink(_ request: DeepLinkRequest) async {
        let resolvedScope = resolveDeepLinkScope(
            scopeFilter: request.scopeFilter,
            dictFilter: request.dictFilter
        )
        if request.persistScope, let resolvedScope {
            selectedScope = resolvedScope
            temporaryScopeOverride = nil
        }

        let trimmed = request.word.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            closeArticle()
            updateQuery("")
            return
        }

        if request.mode == .fullText {
            temporaryScopeOverride = nil
            if let resolvedScope, !request.persistScope {
                selectedScope = resolvedScope
            }
            closeArticle()
            searchMode = .fullText
            updateQuery(trimmed)
            return
        }

        searchMode = .headwords
        query = trimmed
        let overrideScope = request.persistScope ? nil : resolvedScope
        await openWord(trimmed, pushHistory: true, scopeOverride: overrideScope)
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
            await reloadHistory()
            await syncCoordinator.notifyLocalChanges()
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
        pronunciation.stop()
        currentLookup = nil
        temporaryScopeOverride = nil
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
            await reloadBookmarks()
            await syncCoordinator.notifyLocalChanges()
            await rerenderCurrent()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Quick Lookup (OCR / Transient Preview)

    /// Perform a transient dictionary lookup (with automatic lemma fallback) without mutating
    /// `currentLookup` or recording search history. Used by the OCR word preview sheet.
    public func quickLookup(word: String) async -> LookupResult? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            return try await library.lookup(
                query: trimmed,
                scope: selectedScope,
                theme: effectiveTheme,
                fontScale: fontScale
            )
        } catch {
            return nil
        }
    }

    /// Return fuzzy/prefix headword suggestions for an OCR token that had no exact or lemma match.
    public func quickSuggestions(for word: String, limit: UInt32 = 5) async -> [SearchHit] {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        do {
            return try await library.search(query: trimmed, scope: selectedScope, limit: limit)
        } catch {
            return []
        }
    }

    /// Toggle bookmark status for an entry from a transient preview (e.g. OCR sheet)
    /// without altering `currentLookup`. Returns the updated bookmarked state.
    @discardableResult
    public func toggleBookmark(for entry: LookupEntryMeta) async -> Bool {
        do {
            let bookmarked = try await library.toggleBookmark(
                word: entry.headword,
                dictId: entry.dictId,
                snippet: entry.snippet
            )
            await reloadBookmarks()
            await syncCoordinator.notifyLocalChanges()
            return bookmarked
        } catch {
            errorMessage = error.localizedDescription
            return entry.bookmarked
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
            await loadWordOfTheDay()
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
        case "zip":
            try await importZipArchive(url)
        default:
            throw TheDictError(
                "Unsupported file format: .\(ext). Supported: .mdx, .ifo, .dsl, .dsl.dz, .slob, .thedict, .lemma, .zip, or a dictionary folder."
            )
        }
    }

    private func importZipArchive(_ zipURL: URL) async throws {
        let extractedDir = try await Task.detached(priority: .userInitiated) {
            try ZipExtractor.extractToTemporaryDirectory(archiveURL: zipURL)
        }.value
        defer { try? FileManager.default.removeItem(at: extractedDir) }
        try await importDirectoryContents(extractedDir)
    }

    // MARK: - Catalog Downloads & Custom URL Import

    public func activeDownload(for itemId: String) -> ActiveDownload? {
        activeDownloads[itemId]
    }

    public func isCatalogItemInstalled(_ item: CatalogDictionary) -> Bool {
        let currentIds = Set(dictionaries.map(\.id))
        if let mappedIds = installedCatalogDictIds[item.id],
           mappedIds.contains(where: { currentIds.contains($0) }) {
            return true
        }
        // Smart fallback matching against loaded dictionaries
        if item.id == DictionaryCatalog.webster1913.id {
            return dictionaries.contains { dict in
                let hay = "\(dict.id) \(dict.title)".lowercased()
                return hay.contains("webster") && hay.contains("1913")
            }
        }
        if item.source == .freeDict, item.id.hasPrefix("freedict-") {
            let pairCode = String(item.id.dropFirst("freedict-".count)).lowercased()
            let titleLower = item.title.lowercased()
            let hyphenTitle = item.title.replacingOccurrences(of: " → ", with: " - ").lowercased()
            return dictionaries.contains { dict in
                let hay = "\(dict.id) \(dict.title)".lowercased()
                return hay.contains(pairCode) || hay.contains(titleLower) || hay.contains(hyphenTitle)
            }
        }
        return false
    }

    public func startCatalogDownload(_ item: CatalogDictionary) {
        guard activeDownloads[item.id] == nil else { return }

        let itemId = item.id
        let title = item.title
        let url = item.downloadURL
        let expectedSize = item.sizeBytes

        activeDownloads[itemId] = ActiveDownload(
            id: itemId,
            title: title,
            phase: .downloading(receivedBytes: 0, totalBytes: expectedSize ?? 0)
        )

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDownloadAndImport(
                itemId: itemId,
                title: title,
                url: url,
                expectedSizeBytes: expectedSize,
                trackAsCatalogId: itemId
            )
        }
        downloadTasks[itemId] = task
    }

    public func startCustomURLDownload(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            errorMessage = "Please enter a valid http:// or https:// dictionary URL."
            return
        }

        let itemId = "custom:\(url.absoluteString)"
        guard activeDownloads[itemId] == nil else { return }

        let title = url.lastPathComponent.isEmpty ? (url.host ?? "Dictionary") : url.lastPathComponent
        activeDownloads[itemId] = ActiveDownload(
            id: itemId,
            title: title,
            phase: .downloading(receivedBytes: 0, totalBytes: 0)
        )

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDownloadAndImport(
                itemId: itemId,
                title: title,
                url: url,
                expectedSizeBytes: nil,
                trackAsCatalogId: nil
            )
        }
        downloadTasks[itemId] = task
    }

    public func cancelDownload(itemId: String) {
        downloadTasks[itemId]?.cancel()
        downloadTasks[itemId] = nil
        activeDownloads[itemId] = nil
    }

    private func runDownloadAndImport(
        itemId: String,
        title: String,
        url: URL,
        expectedSizeBytes: Int64?,
        trackAsCatalogId: String?
    ) async {
        defer {
            activeDownloads[itemId] = nil
            downloadTasks[itemId] = nil
        }

        var downloadedFileURL: URL?
        var extractedTempDir: URL?
        defer {
            if let extractedTempDir {
                try? FileManager.default.removeItem(at: extractedTempDir)
            }
            if let downloadedFileURL {
                try? FileManager.default.removeItem(at: downloadedFileURL.deletingLastPathComponent())
            }
        }

        do {
            let fileURL = try await CatalogDownloader.download(
                from: url,
                expectedSizeBytes: expectedSizeBytes
            ) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, var current = self.activeDownloads[itemId] else { return }
                    current.phase = .downloading(receivedBytes: received, totalBytes: total)
                    self.activeDownloads[itemId] = current
                }
            }
            downloadedFileURL = fileURL
            try Task.checkCancellation()

            let beforeIds = Set(dictionaries.map(\.id))

            if fileURL.pathExtension.lowercased() == "zip" {
                if var current = activeDownloads[itemId] {
                    current.phase = .extracting
                    activeDownloads[itemId] = current
                }
                let extracted = try await Task.detached(priority: .userInitiated) {
                    try ZipExtractor.extractToTemporaryDirectory(archiveURL: fileURL)
                }.value
                extractedTempDir = extracted
                try Task.checkCancellation()

                if var current = activeDownloads[itemId] {
                    current.phase = .importing
                    activeDownloads[itemId] = current
                }
                try await importDirectoryContents(extracted)
            } else {
                if var current = activeDownloads[itemId] {
                    current.phase = .importing
                    activeDownloads[itemId] = current
                }
                try await importSingleFile(fileURL)
            }

            let updated = try await library.listDictionaries()
            dictionaries = updated
            await loadWordOfTheDay()

            if let catalogId = trackAsCatalogId {
                let newIds = updated.map(\.id).filter { !beforeIds.contains($0) }
                if !newIds.isEmpty {
                    installedCatalogDictIds[catalogId] = newIds
                    persistInstalledCatalogMap()
                }
            }
        } catch is CancellationError {
            // User cancelled — no error alert needed
        } catch {
            errorMessage = "Failed to install \(title): \(error.localizedDescription)"
        }
    }

    private func persistInstalledCatalogMap() {
        userDefaults.set(installedCatalogDictIds, forKey: Self.installedCatalogMapKey)
    }

    private func pruneInstalledCatalogMap(removedDictId: String) {
        var changed = false
        for (catalogId, ids) in installedCatalogDictIds {
            let filtered = ids.filter { $0 != removedDictId }
            if filtered.count != ids.count {
                changed = true
                if filtered.isEmpty {
                    installedCatalogDictIds.removeValue(forKey: catalogId)
                } else {
                    installedCatalogDictIds[catalogId] = filtered
                }
            }
        }
        if changed {
            persistInstalledCatalogMap()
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
            await loadWordOfTheDay()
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
            pruneInstalledCatalogMap(removedDictId: dict.id)
            if selectedScope == .dictionary(dict.id) {
                await selectScope(.all)
            } else {
                await loadWordOfTheDay()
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
            await syncCoordinator.notifyLocalChanges()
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
            await syncCoordinator.notifyLocalChanges()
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
            await syncCoordinator.notifyLocalChanges()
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
        await syncCoordinator.notifyLocalChanges()
    }
}
