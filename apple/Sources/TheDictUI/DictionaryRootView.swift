import SwiftUI
import UniformTypeIdentifiers
import TheDictCore
#if os(macOS)
import AppKit
#endif

/// Main dictionary experience combining Redict's instant search + preview list
/// with macOS Dictionary.app's multi-dictionary switching and article browsing.
public struct DictionaryRootView: View {
    @Bindable private var store: DictionaryStore
    private let router: DeepLinkRouter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDictionariesSheet = false
    @State private var showCatalogSheet = false
    @State private var showCustomURLSheet = false
    @State private var showBookmarksSheet = false
    @State private var showAppearancePopover = false
    @State private var showClipboardOnboarding = false
    @State private var clipboardBannerWord: String?
    @State private var lastPasteboardChangeCount: Int = -1
    @State private var showImporter = false
    @State private var importMode: ImportPickerMode = .file
    @State private var pendingPostManagerAction: PostManagerAction?
    @State private var activeSectionDictId: String?
    @State private var scrollRequest: ArticleScrollRequest?
    @State private var speakMenuRequest: PronunciationSpeakRequest?
    @State private var voicePickerDictId: String?
    @FocusState private var searchFocused: Bool

    private enum ImportPickerMode {
        case file
        case folder

        var allowedContentTypes: [UTType] {
            switch self {
            case .file: return [.data, .item]
            case .folder: return [.folder]
            }
        }
    }

    private enum PostManagerAction {
        case importFile
        case importFolder
        case browseCatalog
        case downloadURL
        case clipboardGuide
    }

    public init(store: DictionaryStore, router: DeepLinkRouter = .shared) {
        self.store = store
        self.router = router
    }

    private var enabledDictionaries: [DictionaryInfo] {
        store.dictionaries.filter(\.enabled)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchHeader
                #if os(iOS)
                clipboardLookupBanner
                #endif
                activeDictionaryFilterBar
                searchModeBar
                quickJumpBar
                Divider()
                contentArea
            }
            .onChange(of: store.currentLookup?.query) { _, _ in
                store.pronunciation.stop()
                activeSectionDictId = store.currentLookup?.sections.first?.dictId
                scrollRequest = nil
            }
            .navigationTitle("")
            #if os(iOS)
            .navigationBarHidden(true)
            #endif
            .task {
                store.systemColorScheme = colorScheme
                await store.loadInitialState()
                await drainPendingDeepLink()
                drainPendingCommand()
                #if os(iOS)
                checkClipboardOnForeground()
                #endif
            }
            .onChange(of: router.pendingRequest) { _, _ in
                Task { await drainPendingDeepLink() }
            }
            .onChange(of: router.pendingCommand) { _, _ in
                drainPendingCommand()
            }
            .onChange(of: scenePhase) { _, newPhase in
                #if os(iOS)
                if newPhase == .active {
                    checkClipboardOnForeground()
                }
                #endif
            }
            .onChange(of: colorScheme) { _, newScheme in
                Task { await store.updateSystemColorScheme(newScheme) }
            }
            .sheet(isPresented: $showDictionariesSheet, onDismiss: {
                guard let action = pendingPostManagerAction else { return }
                pendingPostManagerAction = nil
                switch action {
                case .importFile:
                    importMode = .file
                    showImporter = true
                case .importFolder:
                    importMode = .folder
                    showImporter = true
                case .browseCatalog:
                    showCatalogSheet = true
                case .downloadURL:
                    showCustomURLSheet = true
                case .clipboardGuide:
                    showClipboardOnboarding = true
                }
            }) {
                DictionariesManagerView(
                    store: store,
                    onRequestBrowseCatalog: {
                        pendingPostManagerAction = .browseCatalog
                        showDictionariesSheet = false
                    },
                    onRequestDownloadURL: {
                        pendingPostManagerAction = .downloadURL
                        showDictionariesSheet = false
                    },
                    onRequestImportFile: {
                        pendingPostManagerAction = .importFile
                        showDictionariesSheet = false
                    },
                    onRequestImportFolder: {
                        pendingPostManagerAction = .importFolder
                        showDictionariesSheet = false
                    },
                    onRequestClipboardGuide: {
                        pendingPostManagerAction = .clipboardGuide
                        showDictionariesSheet = false
                    }
                )
            }
            .sheet(isPresented: $showCatalogSheet) {
                DictionaryCatalogView(store: store)
            }
            .sheet(isPresented: $showCustomURLSheet) {
                CustomURLDownloadSheet(store: store)
            }
            #if os(iOS)
            .sheet(isPresented: $showClipboardOnboarding) {
                ClipboardOnboardingSheet(store: store)
            }
            #endif
            .sheet(isPresented: $showBookmarksSheet) {
                BookmarksHistoryView(store: store, onSelectWord: { word in
                    showBookmarksSheet = false
                    Task { await store.openWord(word) }
                })
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: importMode.allowedContentTypes,
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        await store.importFile(url: url)
                    }
                }
            }
            .alert("Error", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
            .confirmationDialog(
                "Pronunciation",
                isPresented: Binding(
                    get: { speakMenuRequest != nil },
                    set: { if !$0 { speakMenuRequest = nil } }
                ),
                presenting: speakMenuRequest
            ) { req in
                Button("Pronounce Slowly") {
                    store.pronunciation.handleSpeakRequest(
                        PronunciationSpeakRequest(
                            dictId: req.dictId,
                            headword: req.headword,
                            languageHint: req.languageHint,
                            audioUrl: req.audioUrl,
                            slow: true
                        )
                    )
                }
                Button("Voice & Language for Dictionary…") {
                    voicePickerDictId = req.dictId
                }
                if store.pronunciation.preference(for: req.dictId).isDisabled {
                    Button("Enable TTS for Dictionary") {
                        store.pronunciation.setPreference(.auto, for: req.dictId)
                    }
                } else {
                    Button("Disable TTS for Dictionary", role: .destructive) {
                        store.pronunciation.setPreference(.disabled, for: req.dictId)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { req in
                let title = store.dictionaries.first(where: { $0.id == req.dictId })?.shortTitle ?? req.dictId
                Text("\(req.headword) · \(title)")
            }
            .sheet(isPresented: Binding(
                get: { voicePickerDictId != nil },
                set: { if !$0 { voicePickerDictId = nil } }
            )) {
                if let dictId = voicePickerDictId {
                    DictionaryVoicePickerSheet(
                        dictId: dictId,
                        dictTitle: store.dictionaries.first(where: { $0.id == dictId })?.title ?? dictId,
                        dictIndexLanguage: store.dictionaries.first(where: { $0.id == dictId })?.indexLanguage ?? "",
                        pronunciation: store.pronunciation
                    )
                }
            }
        }
    }

    // MARK: - Top Search Bar (Redict-style clean header)

    private var searchHeader: some View {
        HStack(spacing: 10) {
            if store.currentLookup != nil {
                Button {
                    Task { await store.navigateBack() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("back-button")
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 15))

                TextField("Look up a word…", text: Binding(
                    get: { store.query },
                    set: { newVal in
                        if store.currentLookup != nil {
                            store.closeArticle()
                        }
                        store.updateQuery(newVal)
                    }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .medium))
                .focused($searchFocused)
                .accessibilityIdentifier("search-field")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .onSubmit {
                    Task { await store.submitQuery() }
                }

                if !store.query.isEmpty {
                    Button {
                        store.updateQuery("")
                        store.closeArticle()
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                    .accessibilityIdentifier("clear-search-button")
                } else {
                    #if os(iOS)
                    SystemPasteButton { pasted in
                        let cleaned = ClipboardSanitizer.extractLookupWord(from: pasted)
                            ?? pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return }
                        clipboardBannerWord = nil
                        searchFocused = false
                        store.query = cleaned
                        Task { await store.openWord(cleaned) }
                    }
                    .frame(width: 28, height: 28)
                    #endif
                }

                if enabledDictionaries.count >= 2 || !store.groups.isEmpty || !store.selectedScope.isAll {
                    dictionaryFilterMenu
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            #if os(macOS)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            #else
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            #endif

            if let lookup = store.currentLookup, lookup.found {
                let isBookmarked = lookup.entries.first?.bookmarked ?? false
                Button {
                    Task { await store.toggleCurrentBookmark() }
                } label: {
                    Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 17))
                        .foregroundStyle(isBookmarked ? TheDictBrand.accent : .primary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help(isBookmarked ? "Remove Bookmark" : "Add Bookmark")
                .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Add Bookmark")
                .accessibilityIdentifier("bookmark-toggle-button")

                Button {
                    showAppearancePopover.toggle()
                } label: {
                    Image(systemName: "textformat.size")
                        .font(.system(size: 17))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Appearance")
                .accessibilityLabel("Appearance")
                .accessibilityIdentifier("appearance-button")
                .popover(isPresented: $showAppearancePopover) {
                    appearanceControls
                        .padding()
                        .frame(width: 280)
                        .presentationCompactAdaptation(.popover)
                }
            } else {
                #if os(macOS)
                Button {
                    showCatalogSheet = true
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 17))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Dictionary Catalog")
                .accessibilityLabel("Dictionary Catalog")
                .accessibilityIdentifier("header-catalog-button")
                #endif

                Button {
                    showBookmarksSheet = true
                } label: {
                    Image(systemName: "bookmark")
                        .font(.system(size: 17))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Bookmarks")
                .accessibilityLabel("Bookmarks")
                .accessibilityIdentifier("bookmarks-button")

                Button {
                    showDictionariesSheet = true
                } label: {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 17))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Dictionaries")
                .accessibilityLabel("Dictionaries")
                .accessibilityIdentifier("dictionaries-button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Dictionary Filter Menu & Active Filter Chip

    private var dictionaryFilterMenu: some View {
        Menu {
            Button {
                Task { await store.selectScope(.all) }
            } label: {
                if store.selectedScope.isAll {
                    Label("All Dictionaries", systemImage: "checkmark")
                } else {
                    Text("All Dictionaries")
                }
            }

            if !store.groups.isEmpty {
                Section("Groups") {
                    ForEach(store.groups) { group in
                        Button {
                            Task { await store.selectScope(.group(group.id)) }
                        } label: {
                            if store.selectedScope == .group(group.id) {
                                Label(group.name, systemImage: "checkmark")
                            } else {
                                Label(group.name, systemImage: group.resolvedIcon)
                            }
                        }
                    }
                }

                Section("Dictionaries") {
                    ForEach(enabledDictionaries) { dict in
                        Button {
                            Task { await store.selectScope(.dictionary(dict.id)) }
                        } label: {
                            if store.selectedScope == .dictionary(dict.id) {
                                Label(dict.title, systemImage: "checkmark")
                            } else {
                                Text(dict.title)
                            }
                        }
                    }
                }
            } else {
                ForEach(enabledDictionaries) { dict in
                    Button {
                        Task { await store.selectScope(.dictionary(dict.id)) }
                    } label: {
                        if store.selectedScope == .dictionary(dict.id) {
                            Label(dict.title, systemImage: "checkmark")
                        } else {
                            Text(dict.title)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: store.selectedScope.isAll
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(store.selectedScope.isAll ? Color.secondary : TheDictBrand.accent)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter Dictionary")
        .accessibilityIdentifier("dictionary-filter-menu")
    }

    private var activeFilterChipContent: (icon: String, title: String, isTemporary: Bool)? {
        let isTemporary = store.temporaryScopeOverride != nil
        switch store.effectiveLookupScope {
        case .all:
            return nil
        case .group(let groupId):
            guard let group = store.groups.first(where: { $0.id == groupId }) else { return nil }
            return (group.resolvedIcon, group.name, isTemporary)
        case .dictionary(let dictId):
            guard let dict = store.dictionaries.first(where: { $0.id == dictId }) else { return nil }
            return ("line.3.horizontal.decrease", dict.shortTitle, isTemporary)
        }
    }

    @ViewBuilder
    private var activeDictionaryFilterBar: some View {
        if let chip = activeFilterChipContent {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: chip.icon)
                        .font(.system(size: 11, weight: .semibold))
                    Text(chip.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Button {
                        Task {
                            if chip.isTemporary {
                                await store.clearTemporaryScopeOverride()
                            } else {
                                await store.selectScope(.all)
                            }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Dictionary Filter")
                    .accessibilityIdentifier("clear-dictionary-filter")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                .foregroundStyle(TheDictBrand.accent)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func drainPendingDeepLink() async {
        guard let request = router.consumePending() else { return }
        clipboardBannerWord = nil
        if request.word.isEmpty {
            await store.handleDeepLink(request)
            searchFocused = true
        } else {
            searchFocused = false
            await store.handleDeepLink(request)
        }
    }

    private func drainPendingCommand() {
        guard let command = router.consumePendingCommand() else { return }
        switch command.action {
        case .browseCatalog:
            if showDictionariesSheet {
                pendingPostManagerAction = .browseCatalog
                showDictionariesSheet = false
            } else {
                showBookmarksSheet = false
                showCustomURLSheet = false
                showCatalogSheet = true
            }
        case .manageDictionaries:
            showCatalogSheet = false
            showBookmarksSheet = false
            showCustomURLSheet = false
            showDictionariesSheet = true
        case .downloadFromURL:
            if showDictionariesSheet {
                pendingPostManagerAction = .downloadURL
                showDictionariesSheet = false
            } else {
                showCatalogSheet = false
                showBookmarksSheet = false
                showCustomURLSheet = true
            }
        case .importFile:
            if showDictionariesSheet {
                pendingPostManagerAction = .importFile
                showDictionariesSheet = false
            } else {
                showCatalogSheet = false
                showBookmarksSheet = false
                showCustomURLSheet = false
                importMode = .file
                showImporter = true
            }
        case .showBookmarks:
            showDictionariesSheet = false
            showCatalogSheet = false
            showCustomURLSheet = false
            showBookmarksSheet = true
        case .focusSearch:
            showDictionariesSheet = false
            showCatalogSheet = false
            showBookmarksSheet = false
            showCustomURLSheet = false
            searchFocused = true
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var clipboardLookupBanner: some View {
        if let word = clipboardBannerWord {
            HStack(spacing: 8) {
                Button {
                    clipboardBannerWord = nil
                    searchFocused = false
                    store.query = word
                    Task { await store.openWord(word) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Look up “\(word)”")
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(TheDictBrand.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("clipboard-banner-lookup")

                Spacer(minLength: 4)

                Button {
                    clipboardBannerWord = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Clipboard Suggestion")
                .accessibilityIdentifier("clipboard-banner-dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(TheDictBrand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func checkClipboardOnForeground() {
        let mode = store.clipboardAutoLookupMode
        guard mode != .off else { return }

        let pb = UIPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = currentCount

        guard pb.hasStrings else { return }
        guard let candidate = ClipboardSanitizer.extractLookupWord(from: pb.string) else { return }

        // Avoid re-suggesting the word already on screen
        if let current = store.currentLookup?.query,
           current.caseInsensitiveCompare(candidate) == .orderedSame {
            return
        }

        switch mode {
        case .off:
            break
        case .banner:
            clipboardBannerWord = candidate
        case .autoOpen:
            clipboardBannerWord = nil
            searchFocused = false
            store.query = candidate
            Task { await store.openWord(candidate) }
        }
    }
    #endif

    @ViewBuilder
    private var searchModeBar: some View {
        if !store.isImporting,
           store.currentLookup == nil,
           !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !store.dictionaries.isEmpty {
            Picker("Search Mode", selection: Binding(
                get: { store.searchMode },
                set: { store.setSearchMode($0) }
            )) {
                ForEach(SearchMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .accessibilityIdentifier("search-mode-picker")
        }
    }

    @ViewBuilder
    private var quickJumpBar: some View {
        if !store.isImporting,
           let lookup = store.currentLookup,
           lookup.found,
           lookup.sections.count >= 2 {
            let currentActiveId: String? = {
                if let active = activeSectionDictId,
                   lookup.sections.contains(where: { $0.dictId == active }) {
                    return active
                }
                return lookup.sections.first?.dictId
            }()
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(lookup.sections) { section in
                            let isActive = currentActiveId == section.dictId
                            let isCollapsed = store.collapsedDictIds.contains(section.dictId)
                            Button {
                                activeSectionDictId = section.dictId
                                if isCollapsed {
                                    store.setDictionaryCollapsed(section.dictId, collapsed: false)
                                }
                                scrollRequest = ArticleScrollRequest(anchorId: section.anchorId)
                            } label: {
                                HStack(spacing: 4) {
                                    if isCollapsed {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    Text(section.dictShortTitle)
                                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                                        .lineLimit(1)
                                    if section.entryCount > 1 {
                                        Text("\(section.entryCount)")
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(
                                                (isActive ? TheDictBrand.accent : Color.secondary).opacity(0.16),
                                                in: Capsule()
                                            )
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isActive
                                        ? AnyShapeStyle(TheDictBrand.accent.opacity(0.16))
                                        : AnyShapeStyle(.quaternary.opacity(0.6)),
                                    in: Capsule()
                                )
                                .foregroundStyle(isActive ? TheDictBrand.accent : Color.secondary)
                                .opacity(isCollapsed && !isActive ? 0.65 : 1.0)
                            }
                            .buttonStyle(.plain)
                            .id(section.dictId)
                            .accessibilityLabel(section.dictTitle)
                            .accessibilityIdentifier("quick-jump-\(section.dictId)")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
                .onChange(of: activeSectionDictId) { _, newId in
                    guard let newId else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
            .accessibilityIdentifier("quick-jump-bar")
        }
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var contentArea: some View {
        if store.isImporting {
            VStack(spacing: 12) {
                ProgressView()
                Text("Importing dictionary…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let lookup = store.currentLookup {
            #if canImport(WebKit)
            VStack(spacing: 0) {
                if let banner = store.pronunciation.statusBanner, !banner.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.45))
                }
                ArticleWebView(
                    html: lookup.html,
                    library: store.library,
                    collapsedDictIds: store.collapsedDictIds,
                    scrollRequest: scrollRequest,
                    speakingDictId: store.pronunciation.speakingDictId,
                    ttsAvailability: store.pronunciation.ttsAvailabilityMap(
                        for: lookup.sections,
                        dictionaries: store.dictionaries
                    ),
                    onNavigateWord: { targetWord in
                        Task { await store.openWord(targetWord) }
                    },
                    onActiveSectionChange: { dictId in
                        activeSectionDictId = dictId
                    },
                    onSectionToggle: { dictId, collapsed in
                        store.setDictionaryCollapsed(dictId, collapsed: collapsed)
                    },
                    onPlayAudioResource: { dictId, resourcePath in
                        let section = lookup.sections.first(where: { $0.dictId == dictId })
                        store.pronunciation.playAudioResource(
                            dictId: dictId,
                            resourcePath: resourcePath,
                            fallbackWord: section?.headword ?? lookup.query,
                            fallbackLanguageHint: section?.indexLanguage ?? ""
                        )
                    },
                    onSpeakRequest: { request in
                        store.pronunciation.handleSpeakRequest(request)
                    },
                    onSpeakMenuRequest: { request in
                        speakMenuRequest = request
                    }
                )
            }
            #else
            ScrollView {
                Text(lookup.entries.map(\.snippet).joined(separator: "\n\n"))
                    .padding()
            }
            #endif
        } else if !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchResultsList
        } else if store.dictionaries.isEmpty {
            emptyLibraryState
        } else {
            editorialHomeView
        }
    }

    // Redict-style dense, scannable results list with 1-line definition preview
    @ViewBuilder
    private var searchResultsList: some View {
        let trimmedQuery = store.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.isBuildingFullTextIndex {
            VStack(spacing: 12) {
                if let prog = store.indexingProgress, prog.total > 0 {
                    ProgressView(value: prog.fraction)
                        .frame(maxWidth: 220)
                    Text("Building full-text index… \(prog.percent)%")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    ProgressView()
                    Text("Building full-text index…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if let dictId = store.indexingProgress?.dictId,
                   !dictId.isEmpty,
                   let dict = store.dictionaries.first(where: { $0.id == dictId }) {
                    Text(dict.shortTitle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("fulltext-indexing-progress")
        } else if store.searchHits.isEmpty {
            VStack(spacing: 8) {
                Text("No matches")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                if store.searchMode == .fullText {
                    Text("Try different words or wrap an exact phrase in quotes.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                } else {
                    Text("Tip: use * for any characters and ? for a single character (e.g. s*dipity, ??at).")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                Section {
                    ForEach(store.searchHits) { hit in
                        Button {
                            searchFocused = false
                            Task { await store.openHit(hit) }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(hit.word)
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    if let lemmaFor = hit.lemmaFor, !lemmaFor.isEmpty {
                                        Text("← \(lemmaFor)")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(TheDictBrand.accent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(TheDictBrand.accent.opacity(0.12), in: Capsule())
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if !store.selectedScope.isSingleDictionary {
                                        Text(hit.dictTitle)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                if let marked = hit.snippetHtml, !marked.isEmpty {
                                    Text(Self.attributedSnippet(fromMarkedHtml: marked))
                                        .font(.system(size: 14))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                } else if !hit.snippet.isEmpty {
                                    Text(hit.snippet)
                                        .font(.system(size: 14))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    if store.isAutoFullTextFallback {
                        Text("Matches in definitions")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                if store.searchMode == .headwords,
                   !store.isAutoFullTextFallback,
                   store.searchHits.count < 5,
                   trimmedQuery.count >= 2,
                   !DictionaryStore.isWildcardQuery(trimmedQuery) {
                    Section {
                        Button {
                            store.setSearchMode(.fullText)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .foregroundStyle(TheDictBrand.accent)
                                Text("Search inside definitions for “\(trimmedQuery)”")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(TheDictBrand.accent)
                                Spacer()
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-in-definitions-footer")
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private static func attributedSnippet(fromMarkedHtml html: String) -> AttributedString {
        var result = AttributedString()
        var remaining = html[...]
        let openTag = "<mark>"
        let closeTag = "</mark>"

        while !remaining.isEmpty {
            if let openRange = remaining.range(of: openTag) {
                let before = unescapeBasicHtml(String(remaining[..<openRange.lowerBound]))
                if !before.isEmpty {
                    result.append(AttributedString(before))
                }
                let afterOpen = remaining[openRange.upperBound...]
                if let closeRange = afterOpen.range(of: closeTag) {
                    let highlighted = unescapeBasicHtml(String(afterOpen[..<closeRange.lowerBound]))
                    if !highlighted.isEmpty {
                        var markAttr = AttributedString(highlighted)
                        markAttr.font = .system(size: 14, weight: .semibold)
                        markAttr.foregroundColor = .primary
                        markAttr.backgroundColor = TheDictBrand.accent.opacity(0.16)
                        result.append(markAttr)
                    }
                    remaining = afterOpen[closeRange.upperBound...]
                } else {
                    let tail = unescapeBasicHtml(String(afterOpen))
                    if !tail.isEmpty {
                        result.append(AttributedString(tail))
                    }
                    break
                }
            } else {
                let tail = unescapeBasicHtml(String(remaining))
                if !tail.isEmpty {
                    result.append(AttributedString(tail))
                }
                break
            }
        }
        return result
    }

    private static func unescapeBasicHtml(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private var activeScopeDictionaries: (header: String, dicts: [DictionaryInfo]) {
        if case .group(let groupId) = store.selectedScope,
           let group = store.groups.first(where: { $0.id == groupId }) {
            let byId = Dictionary(uniqueKeysWithValues: store.dictionaries.map { ($0.id, $0) })
            let groupDicts = group.dictIds.compactMap { byId[$0] }
            return ("Group: \(group.name)", groupDicts)
        }
        return ("Searching in", enabledDictionaries)
    }

    private static func formatCompactEntryCount(_ count: Int64) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000.0
            return String(format: "%.1fM", millions).replacingOccurrences(of: ".0M", with: "M")
        }
        if count >= 10_000 {
            return "\(count / 1_000)k"
        }
        if count >= 1_000 {
            let thousands = Double(count) / 1_000.0
            return String(format: "%.1fk", thousands).replacingOccurrences(of: ".0k", with: "k")
        }
        return "\(count)"
    }

    private var editorialCardSurface: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor).opacity(0.75)
        #else
        Color(.secondarySystemBackground).opacity(0.72)
        #endif
    }

    private var editorialCardBorder: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor).opacity(0.65)
        #else
        Color.primary.opacity(0.08)
        #endif
    }

    private var editorialHomeView: some View {
        List {
            if let wotd = store.wordOfTheDay {
                Section {
                    wordOfTheDayCard(wotd)
                        .frame(maxWidth: 680, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            let scopeInfo = activeScopeDictionaries
            if !scopeInfo.dicts.isEmpty {
                Section {
                    activeDictionariesStrip(header: scopeInfo.header, dicts: scopeInfo.dicts)
                        .frame(maxWidth: 680, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            if store.history.isEmpty {
                Section {
                    searchTipsCard
                        .frame(maxWidth: 680, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 16, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(store.history) { item in
                        Button {
                            searchFocused = false
                            Task { await store.openWord(item.word) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: store.historySortMode == .mostLookedUp ? "flame" : "clock")
                                    .foregroundStyle(store.historySortMode == .mostLookedUp && item.lookupCount >= 2 ? Color.orange : Color.secondary.opacity(0.6))
                                    .font(.system(size: 14))
                                Text(item.word)
                                    .font(.system(size: 16))
                                Spacer()
                                if item.lookupCount >= 2 {
                                    Text("×\(item.lookupCount)")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                            .frame(maxWidth: 680, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                Task { await store.deleteHistoryItem(item) }
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await store.deleteHistoryItem(item) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 10) {
                        Picker("History Sort", selection: Binding(
                            get: { store.historySortMode },
                            set: { newMode in
                                Task { await store.setHistorySortMode(newMode) }
                            }
                        )) {
                            ForEach(HistorySortMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 180)
                        .accessibilityIdentifier("history-sort-picker")

                        Spacer()
                        Button("Clear") {
                            Task { await store.clearHistory() }
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .scrollContentBackground(.hidden)
        #endif
    }

    private func wordOfTheDayCard(_ wotd: WordOfTheDay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("WORD OF THE DAY")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(TheDictBrand.accent)

                Text(wotd.dictShortTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.65), in: Capsule())

                Spacer(minLength: 4)

                Button {
                    Task { await store.refreshWordOfTheDay() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(.secondary)
                .help("Show another word")
                .accessibilityLabel("Refresh Word of the Day")
                .accessibilityIdentifier("wotd-refresh-button")
            }

            Button {
                searchFocused = false
                Task { await store.openWordOfTheDay() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(wotd.word)
                        .font(.system(size: 26, weight: .bold, design: .serif))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)

                    if !wotd.snippet.isEmpty {
                        Text(wotd.snippet)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            .accessibilityIdentifier("wotd-card")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            editorialCardSurface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(editorialCardBorder, lineWidth: 1)
        )
    }

    private func activeDictionariesStrip(header: String, dicts: [DictionaryInfo]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(header)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Catalog") {
                    showCatalogSheet = true
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(TheDictBrand.accent)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("home-catalog-button")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(dicts) { dict in
                        let isSelected = store.selectedScope == .dictionary(dict.id)
                        Button {
                            Task {
                                if isSelected {
                                    await store.selectScope(.all)
                                } else {
                                    await store.selectScope(.dictionary(dict.id))
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(dict.shortTitle)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                if dict.entryCount > 0 {
                                    Text("·")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.tertiary)
                                    Text(Self.formatCompactEntryCount(dict.entryCount))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(isSelected ? TheDictBrand.accent.opacity(0.85) : .secondary)
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(TheDictBrand.accent.opacity(0.14))
                                    : AnyShapeStyle(editorialCardSurface),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .stroke(
                                        isSelected ? TheDictBrand.accent.opacity(0.45) : editorialCardBorder,
                                        lineWidth: 1
                                    )
                            )
                            .foregroundStyle(isSelected ? TheDictBrand.accent : .primary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("home-dict-chip-\(dict.id)")
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private var searchTipsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SEARCH TIPS")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                searchTipRow(symbol: "asterisk", text: "Use * for any characters (e.g. s*dipity)")
                searchTipRow(symbol: "questionmark", text: "Use ? for a single character (e.g. ??at)")
                searchTipRow(symbol: "doc.text.magnifyingglass", text: "Switch to Full Text to search inside definitions")
                #if os(macOS)
                searchTipRow(symbol: "command", text: "Press ⌘F anytime to jump to search")
                #endif
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            editorialCardSurface.opacity(0.6),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(editorialCardBorder, lineWidth: 1)
        )
        .accessibilityIdentifier("home-search-tips")
    }

    private func searchTipRow(symbol: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 16, alignment: .center)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    private var emptyLibraryState: some View {
        let webster = DictionaryCatalog.webster1913
        let websterDownload = store.activeDownload(for: webster.id)
        let websterMetadata = [
            webster.formattedEntryCount,
            webster.formattedSize,
            webster.license,
        ].compactMap { $0 }.joined(separator: " · ")

        return ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 40))
                        .foregroundStyle(TheDictBrand.accent)
                    Text("Welcome to \(TheDictBrand.wordmark)")
                        .font(.title3.weight(.semibold))
                    Text("Download an open dictionary to start looking up words offline, or import your own files.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.top, 20)

                // Prominent Starter Card for Webster's 1913 Unabridged
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "book.closed.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(TheDictBrand.accent)
                            .frame(width: 42, height: 42)
                            .background(TheDictBrand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("Recommended Starter")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(TheDictBrand.accent)
                                    .textCase(.uppercase)
                            }
                            Text(webster.title)
                                .font(.headline)
                            if !websterMetadata.isEmpty {
                                Text(websterMetadata)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    Text(webster.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let download = websterDownload {
                        VStack(alignment: .leading, spacing: 8) {
                            DownloadProgressBar(download: download) {
                                store.cancelDownload(itemId: webster.id)
                            }
                            Button(role: .cancel) {
                                store.cancelDownload(itemId: webster.id)
                            } label: {
                                Text("Cancel")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        Button {
                            store.startCatalogDownload(webster)
                        } label: {
                            Label("Download Webster's 1913", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("starter-webster-download")
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 20)

                VStack(spacing: 10) {
                    Button {
                        showCatalogSheet = true
                    } label: {
                        Label("Browse Catalog", systemImage: "square.grid.2x2")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 20)
                    .accessibilityIdentifier("browse-catalog-button")

                    HStack(spacing: 12) {
                        Button {
                            importMode = .file
                            showImporter = true
                        } label: {
                            Label("Import File", systemImage: "doc.badge.plus")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            importMode = .folder
                            showImporter = true
                        } label: {
                            Label("Import Folder", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Appearance")
                .font(.headline)

            Picker("Theme", selection: Binding(
                get: { store.themePreference },
                set: { newPref in
                    store.themePreference = newPref
                    Task { await store.rerenderCurrent() }
                }
            )) {
                ForEach(ThemePreference.allCases, id: \.self) { pref in
                    Text(pref.label).tag(pref)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack {
                Text("Text Size")
                    .font(.subheadline)
                Spacer()
                Button("A-") {
                    store.fontScale = max(0.75, store.fontScale - 0.1)
                    Task { await store.rerenderCurrent() }
                }
                .buttonStyle(.bordered)
                Text("\(Int(store.fontScale * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44)
                Button("A+") {
                    store.fontScale = min(2.0, store.fontScale + 0.1)
                    Task { await store.rerenderCurrent() }
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - Dictionaries Manager Sheet

private struct DictionariesManagerView: View {
    @Bindable var store: DictionaryStore
    let onRequestBrowseCatalog: () -> Void
    let onRequestDownloadURL: () -> Void
    let onRequestImportFile: () -> Void
    let onRequestImportFolder: () -> Void
    let onRequestClipboardGuide: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editingGroup: GroupEditorTarget?

    private enum GroupEditorTarget: Identifiable {
        case create
        case edit(DictionaryGroup)

        var id: String {
            switch self {
            case .create: return "new-group"
            case .edit(let group): return group.id
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.dictionaries.isEmpty && store.activeDownloads.isEmpty {
                    ContentUnavailableView {
                        Label("No Dictionaries", systemImage: "books.vertical")
                    } description: {
                        Text("Download an open dictionary from the catalog, or import a file or folder using the + button above.")
                    } actions: {
                        Button("Browse Catalog") {
                            onRequestBrowseCatalog()
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("manager-browse-catalog-button")
                    }
                } else {
                    List {
                        if !store.activeDownloads.isEmpty {
                            Section("Downloading") {
                                ForEach(store.activeDownloads.values.sorted { $0.title < $1.title }) { download in
                                    ActiveDownloadRow(
                                        title: download.title,
                                        download: download,
                                        onCancel: { store.cancelDownload(itemId: download.id) }
                                    )
                                }
                            }
                        }
                        if !store.groups.isEmpty {
                            Section("Groups") {
                                ForEach(store.groups) { group in
                                    Button {
                                        editingGroup = .edit(group)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: group.resolvedIcon)
                                                .font(.system(size: 16))
                                                .foregroundStyle(TheDictBrand.accent)
                                                .frame(width: 24)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(group.name)
                                                    .font(.headline)
                                                    .foregroundStyle(.primary)
                                                Text(groupCountLabel(group.dictIds.count))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .swipeActions {
                                        Button("Delete", role: .destructive) {
                                            Task { await store.deleteGroup(group) }
                                        }
                                    }
                                }
                                .onMove { from, to in
                                    Task { await store.moveGroups(from: from, to: to) }
                                }
                            }

                            Section("Dictionaries") {
                                dictionaryRows
                            }
                        } else {
                            dictionaryRows
                        }

                        Section {
                            Picker("Provider", selection: Binding(
                                get: { store.syncProvider },
                                set: { newProvider in
                                    Task { await store.configureSync(provider: newProvider) }
                                }
                            )) {
                                ForEach(SyncProvider.allCases, id: \.self) { provider in
                                    Text(provider.label).tag(provider)
                                }
                            }
                            .accessibilityIdentifier("sync-provider-picker")

                            HStack {
                                Text(store.syncStatus.descriptionText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if store.syncProvider != .off {
                                    Button("Sync Now") {
                                        Task { await store.syncNow() }
                                    }
                                    .font(.caption.weight(.medium))
                                    .disabled(store.syncStatus == .syncing)
                                }
                            }
                        } header: {
                            Text("Sync")
                        } footer: {
                            Text("Syncs history, bookmarks, notes, and groups. Dictionary files remain stored locally.")
                        }

                        #if os(iOS)
                        Section {
                            Picker("On App Open", selection: Binding(
                                get: { store.clipboardAutoLookupMode },
                                set: { newMode in
                                    let wasOff = store.clipboardAutoLookupMode == .off
                                    store.clipboardAutoLookupMode = newMode
                                    if wasOff && newMode != .off && !store.hasSeenClipboardOnboarding {
                                        onRequestClipboardGuide()
                                    }
                                }
                            )) {
                                ForEach(ClipboardAutoLookupMode.allCases, id: \.self) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .accessibilityIdentifier("settings-clipboard-mode-picker")

                            Button {
                                onRequestClipboardGuide()
                            } label: {
                                Label("Remove iOS Paste Popup…", systemImage: "doc.on.clipboard")
                            }
                            .accessibilityIdentifier("paste-onboarding-button")
                        } header: {
                            Text("Clipboard & Quick Lookup")
                        } footer: {
                            Text(store.clipboardAutoLookupMode.summary)
                        }
                        #endif

                        Section {
                            HStack(spacing: 12) {
                                Text("ї")
                                    .font(.system(size: 26, weight: .regular, design: .serif))
                                    .foregroundStyle(TheDictBrand.accent)
                                    .frame(width: 36, height: 36)
                                    .background(TheDictBrand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(TheDictBrand.wordmark)
                                        .font(.system(.headline, design: .serif))
                                    Text("Offline multi-dictionary library")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                                    Text("v\(version)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        } header: {
                            Text("About")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Dictionaries")
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .automatic) {
                    Button {
                        onRequestBrowseCatalog()
                    } label: {
                        Label("Browse Catalog…", systemImage: "square.grid.2x2")
                    }
                    .accessibilityIdentifier("manager-toolbar-catalog-button")
                }
                ToolbarItem(placement: .automatic) {
                    Menu {
                        addMenuContent
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                #else
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        addMenuContent
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
                #endif
            }
            .sheet(item: $editingGroup) { target in
                GroupEditorSheet(
                    store: store,
                    existingGroup: {
                        if case .edit(let g) = target { return g }
                        return nil
                    }()
                )
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 480, idealHeight: 580)
        #endif
    }

    @ViewBuilder
    private var addMenuContent: some View {
        Button {
            onRequestBrowseCatalog()
        } label: {
            Label("Browse Catalog…", systemImage: "square.grid.2x2")
        }
        Button {
            onRequestDownloadURL()
        } label: {
            Label("Download from URL…", systemImage: "link.badge.plus")
        }
        Divider()
        Button {
            onRequestImportFile()
        } label: {
            Label("Import File…", systemImage: "doc.badge.plus")
        }
        Button {
            onRequestImportFolder()
        } label: {
            Label("Import Folder…", systemImage: "folder.badge.plus")
        }
        if !store.dictionaries.isEmpty {
            Divider()
            Button {
                editingGroup = .create
            } label: {
                Label("New Group…", systemImage: "rectangle.stack.badge.plus")
            }
        }
    }

    @ViewBuilder
    private var dictionaryRows: some View {
        ForEach(store.dictionaries) { dict in
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { dict.enabled },
                    set: { val in Task { await store.setDictionaryEnabled(dict, enabled: val) } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dict.title).font(.headline)
                        HStack(spacing: 6) {
                            Text("\(dict.entryCount) entries")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(dict.sourceFormatLabel)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                            if dict.hasBodyFts {
                                Text("Full-text")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(TheDictBrand.accent)
                            }
                        }
                    }
                }

                Picker("Styling", selection: Binding(
                    get: { TheDictCssMode(rawValue: dict.cssMode) ?? .dictWithTheme },
                    set: { mode in Task { await store.setDictionaryCssMode(dict, mode: mode) } }
                )) {
                    ForEach(TheDictCssMode.allCases, id: \.self) { m in
                        Text(shortCssModeLabel(m)).tag(m)
                    }
                }
                .pickerStyle(.menu)
                .font(.caption)

                HStack {
                    Text("Pronunciation TTS")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Button("Auto (\(dict.indexLanguage.isEmpty ? "Detect" : dict.indexLanguage))") {
                            store.pronunciation.setPreference(.auto, for: dict.id)
                        }
                        Divider()
                        ForEach(store.pronunciation.availableLanguages()) { opt in
                            Button {
                                store.pronunciation.setPreference(.language(opt.code), for: dict.id)
                            } label: {
                                Text(opt.hasEnhancedOrPremium ? "\(opt.displayName) ★" : opt.displayName)
                            }
                        }
                        Divider()
                        Button("Disabled", role: .destructive) {
                            store.pronunciation.setPreference(.disabled, for: dict.id)
                        }
                    } label: {
                        Text(voicePreferenceLabel(for: dict))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(TheDictBrand.accent)
                    }
                }
            }
            .padding(.vertical, 4)
            .swipeActions {
                Button("Delete", role: .destructive) {
                    Task { await store.removeDictionary(dict) }
                }
                if dict.hasBodyFts {
                    Button("Clear Index") {
                        Task { await store.dropFullTextIndex(dict) }
                    }
                    .tint(.orange)
                }
            }
        }
        .onMove { from, to in
            Task { await store.moveDictionaries(from: from, to: to) }
        }
    }

    private func groupCountLabel(_ count: Int) -> String {
        count == 1 ? "1 dictionary" : "\(count) dictionaries"
    }

    private func shortCssModeLabel(_ mode: TheDictCssMode) -> String {
        switch mode {
        case .dictWithTheme: return "Dict + Theme"
        case .unified: return "Unified"
        case .dictRaw: return "Original CSS"
        }
    }

    private func voicePreferenceLabel(for dict: DictionaryInfo) -> String {
        switch store.pronunciation.preference(for: dict.id) {
        case .auto:
            if !dict.indexLanguage.isEmpty {
                return "Auto (\(dict.indexLanguage))"
            }
            return "Auto"
        case .disabled:
            return "Disabled"
        case .language(let code), .voice(_, let code):
            return PronunciationLanguage.displayName(forLanguageCode: code)
        }
    }
}

// MARK: - Dictionary Voice Picker Sheet

private struct DictionaryVoicePickerSheet: View {
    let dictId: String
    let dictTitle: String
    let dictIndexLanguage: String
    let pronunciation: PronunciationAudioService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        pronunciation.setPreference(.auto, for: dictId)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Automatic")
                                    .foregroundStyle(.primary)
                                Text(dictIndexLanguage.isEmpty
                                     ? "Detect from headword"
                                     : "Use dictionary metadata (\(dictIndexLanguage))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if case .auto = pronunciation.preference(for: dictId) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(TheDictBrand.accent)
                            }
                        }
                    }

                    Button(role: .destructive) {
                        pronunciation.setPreference(.disabled, for: dictId)
                        dismiss()
                    } label: {
                        HStack {
                            Text("Disable Offline TTS")
                            Spacer()
                            if pronunciation.preference(for: dictId).isDisabled {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(TheDictBrand.accent)
                            }
                        }
                    }
                } header: {
                    Text(dictTitle)
                } footer: {
                    Text("★ indicates an Enhanced or Premium neural voice installed on this device.")
                }

                Section("Installed Languages") {
                    let currentCode = pronunciation.preference(for: dictId).languageCode
                    ForEach(pronunciation.availableLanguages()) { opt in
                        Button {
                            pronunciation.setPreference(.language(opt.code), for: dictId)
                            dismiss()
                        } label: {
                            HStack {
                                Text(opt.displayName)
                                    .foregroundStyle(.primary)
                                if opt.hasEnhancedOrPremium {
                                    Text("★")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                Text(opt.code)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                if currentCode?.caseInsensitiveCompare(opt.code) == .orderedSame {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(TheDictBrand.accent)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Pronunciation Voice")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 420, idealHeight: 520)
        #endif
    }
}

// MARK: - Group Editor Sheet

private struct GroupEditorSheet: View {
    @Bindable var store: DictionaryStore
    let existingGroup: DictionaryGroup?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var icon: String
    @State private var selectedDictIds: [String]

    private static let iconOptions = [
        "folder",
        "globe",
        "book",
        "character.book.closed",
        "cpu",
        "graduationcap",
        "star",
        "wrench",
    ]

    init(store: DictionaryStore, existingGroup: DictionaryGroup?) {
        self.store = store
        self.existingGroup = existingGroup
        _name = State(initialValue: existingGroup?.name ?? "")
        _icon = State(initialValue: existingGroup?.resolvedIcon ?? "folder")
        _selectedDictIds = State(initialValue: existingGroup?.dictIds ?? [])
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Group") {
                    TextField("Name (e.g. English, Tech)", text: $name)
                        .accessibilityIdentifier("group-name-field")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.iconOptions, id: \.self) { symbol in
                                let isSelected = icon == symbol
                                Button {
                                    icon = symbol
                                } label: {
                                    Image(systemName: symbol)
                                        .font(.system(size: 16))
                                        .frame(width: 34, height: 34)
                                        .background(
                                            isSelected ? TheDictBrand.accent.opacity(0.18) : Color.secondary.opacity(0.1),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .foregroundStyle(isSelected ? TheDictBrand.accent : Color.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    ForEach(store.dictionaries) { dict in
                        let isIncluded = selectedDictIds.contains(dict.id)
                        Button {
                            if let idx = selectedDictIds.firstIndex(of: dict.id) {
                                selectedDictIds.remove(at: idx)
                            } else {
                                selectedDictIds.append(dict.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isIncluded ? TheDictBrand.accent : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dict.title)
                                        .foregroundStyle(.primary)
                                    if !dict.enabled {
                                        Text("Hidden in All")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Dictionaries")
                } footer: {
                    Text("Groups can include dictionaries that are turned off in All.")
                }

                if selectedDictIds.count >= 2 {
                    Section("Order in Group") {
                        ForEach(selectedDictIds, id: \.self) { dictId in
                            if let dict = store.dictionaries.first(where: { $0.id == dictId }) {
                                Text(dict.title)
                            }
                        }
                        .onMove { from, to in
                            selectedDictIds.move(fromOffsets: from, toOffset: to)
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(existingGroup == nil ? "New Group" : "Edit Group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            _ = await store.saveGroup(
                                id: existingGroup?.id,
                                name: trimmed,
                                icon: icon,
                                dictIds: selectedDictIds
                            )
                            dismiss()
                        }
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 420, idealHeight: 500)
        #endif
    }
}

// MARK: - Bookmarks & History Sheet

private struct BookmarksHistoryView: View {
    @Bindable var store: DictionaryStore
    let onSelectWord: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editingBookmark: BookmarkItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !store.bookmarkCollections.isEmpty {
                    collectionFilterBar
                    Divider()
                }
                List {
                    if store.bookmarks.isEmpty {
                        Text(store.selectedBookmarkCollection == nil ? "No saved words yet." : "No bookmarks in this collection.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.bookmarks) { bm in
                            Button {
                                onSelectWord(bm.word)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(bm.word).font(.headline)
                                        if !bm.collection.isEmpty {
                                            Text(bm.collection)
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                                                .foregroundStyle(TheDictBrand.accent)
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    if !bm.note.isEmpty {
                                        Text(bm.note)
                                            .font(.caption)
                                            .foregroundStyle(.primary.opacity(0.85))
                                            .italic()
                                            .lineLimit(2)
                                    }
                                    if !bm.snippet.isEmpty {
                                        Text(bm.snippet)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button("Delete", role: .destructive) {
                                    Task { await store.deleteBookmark(bm) }
                                }
                                Button("Edit") {
                                    editingBookmark = bm
                                }
                                .tint(TheDictBrand.accent)
                            }
                            .contextMenu {
                                Button {
                                    editingBookmark = bm
                                } label: {
                                    Label("Edit Note & Collection", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    Task { await store.deleteBookmark(bm) }
                                } label: {
                                    Label("Remove Bookmark", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("Bookmarks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editingBookmark) { bm in
                BookmarkEditorSheet(store: store, bookmark: bm)
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 560)
        #endif
    }

    private var collectionFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                collectionChip(title: "All", isSelected: store.selectedBookmarkCollection == nil) {
                    Task { await store.selectBookmarkCollection(nil) }
                }
                ForEach(store.bookmarkCollections) { col in
                    collectionChip(
                        title: "\(col.name) (\(col.count))",
                        isSelected: store.selectedBookmarkCollection == col.name
                    ) {
                        Task { await store.selectBookmarkCollection(col.name) }
                    }
                }
                collectionChip(title: "Uncategorized", isSelected: store.selectedBookmarkCollection == "") {
                    Task { await store.selectBookmarkCollection("") }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func collectionChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? AnyShapeStyle(TheDictBrand.accent.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? TheDictBrand.accent : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}

private struct BookmarkEditorSheet: View {
    @Bindable var store: DictionaryStore
    let bookmark: BookmarkItem
    @Environment(\.dismiss) private var dismiss

    @State private var note: String
    @State private var collection: String

    init(store: DictionaryStore, bookmark: BookmarkItem) {
        self.store = store
        self.bookmark = bookmark
        _note = State(initialValue: bookmark.note)
        _collection = State(initialValue: bookmark.collection)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Word") {
                    Text(bookmark.word)
                        .font(.headline)
                    if !bookmark.snippet.isEmpty {
                        Text(bookmark.snippet)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Collection") {
                    TextField("Collection (e.g. IELTS, Tech)", text: $collection)
                        .accessibilityIdentifier("bookmark-collection-field")

                    if !store.bookmarkCollections.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(store.bookmarkCollections) { col in
                                    Button(col.name) {
                                        collection = col.name
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("Note") {
                    TextEditor(text: $note)
                        .frame(minHeight: 90)
                        .accessibilityIdentifier("bookmark-note-field")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Edit Bookmark")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await store.saveBookmark(
                                word: bookmark.word,
                                dictId: bookmark.dictId,
                                snippet: bookmark.snippet,
                                note: note,
                                collection: collection
                            )
                            dismiss()
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 280, idealHeight: 320)
        #endif
    }
}
