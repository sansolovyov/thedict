#if os(iOS)
import SwiftUI
import TheDictCore

/// Lightweight bottom-sheet preview for a word tapped during OCR scanning.
/// Uses `DictionaryStore.quickLookup` (automatic lemma fallback, no history pollution)
/// and reuses `ArticleWebView` so definitions render identically to the main dictionary.
struct OCRWordPreviewSheet: View {
    @Bindable var store: DictionaryStore
    let word: String
    let onOpenInDictionary: (String) -> Void
    let onDismiss: () -> Void

    @State private var activeWord: String
    @State private var lookup: LookupResult?
    @State private var suggestions: [SearchHit] = []
    @State private var isLoading = true
    @State private var isBookmarked = false

    init(
        store: DictionaryStore,
        word: String,
        onOpenInDictionary: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.word = word
        self.onOpenInDictionary = onOpenInDictionary
        self.onDismiss = onDismiss
        self._activeWord = State(initialValue: word)
    }

    private var resolvedHeadword: String {
        lookup?.entries.first?.headword ?? activeWord
    }

    private var lemmaBadgeText: String? {
        guard let lookup, lookup.found else { return nil }
        if !lookup.resolvedLemmas.isEmpty {
            let head = lookup.entries.first?.headword ?? lookup.resolvedLemmas.first ?? ""
            if !head.isEmpty, head.caseInsensitiveCompare(activeWord) != .orderedSame {
                return "→ \(head)"
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentBody
        }
        .onChange(of: word) { _, newWord in
            activeWord = newWord
        }
        .task(id: activeWord) {
            await performLookup(for: activeWord)
        }
        .onDisappear {
            store.pronunciation.stop()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(activeWord)
                        .font(.headline)
                        .lineLimit(1)

                    if let lemmaBadge = lemmaBadgeText {
                        Text(lemmaBadge)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TheDictBrand.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if let lookup, lookup.found, let first = lookup.entries.first {
                Button {
                    Task {
                        isBookmarked = await store.toggleBookmark(for: first)
                    }
                } label: {
                    Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 16))
                        .foregroundStyle(isBookmarked ? .orange : .primary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Bookmark Word")
                .accessibilityIdentifier("ocr-preview-bookmark-button")
            }

            Button {
                onOpenInDictionary(resolvedHeadword)
            } label: {
                Label("Open", systemImage: "arrow.up.right.square")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(TheDictBrand.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in Dictionary")
            .accessibilityIdentifier("ocr-preview-open-button")

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Preview")
            .accessibilityIdentifier("ocr-preview-close-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var contentBody: some View {
        if isLoading {
            VStack(spacing: 8) {
                ProgressView()
                Text("Looking up “\(activeWord)”…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let lookup, lookup.found {
            #if canImport(WebKit)
            ArticleWebView(
                html: lookup.html,
                library: store.library,
                speakingDictId: store.pronunciation.speakingDictId,
                ttsAvailability: store.pronunciation.ttsAvailabilityMap(
                    for: lookup.sections,
                    dictionaries: store.dictionaries
                ),
                onNavigateWord: { targetWord in
                    activeWord = targetWord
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
                }
            )
            #else
            ScrollView {
                Text(lookup.entries.map(\.snippet).joined(separator: "\n\n"))
                    .padding()
            }
            #endif
        } else {
            noMatchView
        }
    }

    private var noMatchView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("No exact match for “\(activeWord)”")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Similar words")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)

                        ForEach(suggestions) { hit in
                            Button {
                                activeWord = hit.word
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.word)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if !hit.snippet.isEmpty {
                                            Text(hit.snippet)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    onOpenInDictionary(activeWord)
                } label: {
                    Label("Search “\(activeWord)” in Dictionary", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
    }

    private func performLookup(for target: String) async {
        isLoading = true
        suggestions = []
        store.pronunciation.stop()
        defer { isLoading = false }

        let result = await store.quickLookup(word: target)
        lookup = result
        isBookmarked = result?.entries.first?.bookmarked ?? false

        if result == nil || result?.found == false {
            suggestions = await store.quickSuggestions(for: target, limit: 5)
        }
    }
}
#endif
