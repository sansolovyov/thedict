import SwiftUI
import TheDictCore
#if os(macOS)
import AppKit
#endif

public struct DictionaryCatalogView: View {
    @Bindable var store: DictionaryStore
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var freeDictItems: [CatalogDictionary] = []
    @State private var isLoadingFreeDict = false
    @State private var freeDictError: String?
    @State private var showSmallerDictionaries = false
    @State private var showCustomURLSheet = false

    public init(store: DictionaryStore) {
        self.store = store
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredFeatured: [CatalogDictionary] {
        DictionaryCatalog.featured.filter { $0.matches(query: trimmedSearch) }
    }

    private var filteredFreeDict: [CatalogDictionary] {
        let base: [CatalogDictionary]
        if showSmallerDictionaries || !trimmedSearch.isEmpty {
            base = freeDictItems
        } else {
            base = freeDictItems.filter { ($0.entryCount ?? 0) >= DictionaryCatalog.defaultMinimumHeadwords }
        }
        return base.filter { $0.matches(query: trimmedSearch) }
    }

    private var hiddenSmallCount: Int {
        guard !showSmallerDictionaries && trimmedSearch.isEmpty else { return 0 }
        return freeDictItems.filter { ($0.entryCount ?? 0) < DictionaryCatalog.defaultMinimumHeadwords }.count
    }

    private var customActiveDownloads: [ActiveDownload] {
        store.activeDownloads.values
            .filter { $0.id.hasPrefix("custom:") }
            .sorted { $0.title < $1.title }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                catalogSearchBar
                List {
                if !customActiveDownloads.isEmpty {
                    Section("Custom Downloads") {
                        ForEach(customActiveDownloads) { download in
                            ActiveDownloadRow(
                                title: download.title,
                                download: download,
                                onCancel: { store.cancelDownload(itemId: download.id) }
                            )
                        }
                    }
                }

                if !filteredFeatured.isEmpty {
                    Section {
                        ForEach(filteredFeatured) { item in
                            CatalogItemRow(
                                item: item,
                                isInstalled: store.isCatalogItemInstalled(item),
                                activeDownload: store.activeDownload(for: item.id),
                                onDownload: { store.startCatalogDownload(item) },
                                onCancel: { store.cancelDownload(itemId: item.id) }
                            )
                        }
                    } header: {
                        Text("Featured")
                    }
                }

                Section {
                    if isLoadingFreeDict && freeDictItems.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading FreeDict bilingual catalog…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else if let error = freeDictError, freeDictItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Could not load FreeDict catalog", systemImage: "wifi.exclamationmark")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Button("Retry") {
                                Task { await loadFreeDict(forceRefresh: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 6)
                    } else if filteredFreeDict.isEmpty {
                        Text(trimmedSearch.isEmpty
                             ? "No bilingual dictionaries available."
                             : "No FreeDict dictionaries match “\(trimmedSearch)”.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredFreeDict) { item in
                            CatalogItemRow(
                                item: item,
                                isInstalled: store.isCatalogItemInstalled(item),
                                activeDownload: store.activeDownload(for: item.id),
                                onDownload: { store.startCatalogDownload(item) },
                                onCancel: { store.cancelDownload(itemId: item.id) }
                            )
                        }

                        if hiddenSmallCount > 0 {
                            Button {
                                showSmallerDictionaries = true
                            } label: {
                                HStack {
                                    Text("Show \(hiddenSmallCount) smaller dictionaries (< 5k entries)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(TheDictBrand.accent)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    HStack {
                        Text("FreeDict Bilingual")
                        Spacer()
                        if isLoadingFreeDict && !freeDictItems.isEmpty {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                } footer: {
                    if !filteredFreeDict.isEmpty {
                        if showSmallerDictionaries || !trimmedSearch.isEmpty {
                            Text("Showing \(filteredFreeDict.count) open-source bilingual .slob dictionaries from freedict.org.")
                        } else {
                            Text("Showing \(filteredFreeDict.count) high-coverage bilingual dictionaries (5,000+ entries) from freedict.org, sorted by size.")
                        }
                    }
                }

                Section {
                    Button {
                        showCustomURLSheet = true
                    } label: {
                        Label("Download from Custom URL…", systemImage: "link.badge.plus")
                            .foregroundStyle(TheDictBrand.accent)
                    }
                    .accessibilityIdentifier("download-url-footer-button")
                } footer: {
                    Text("Supports direct links to .slob, .mdx, .ifo, .dsl, .dsl.dz, .thedict, or .zip dictionary archives.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityIdentifier("catalog-sheet")
            .navigationTitle("Dictionary Catalog")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .automatic) {
                    Button {
                        showCustomURLSheet = true
                    } label: {
                        Label("From URL…", systemImage: "link.badge.plus")
                    }
                    .help("Download dictionary from a custom URL")
                    .accessibilityLabel("Download from URL")
                    .accessibilityIdentifier("download-url-button")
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
                    Button {
                        showCustomURLSheet = true
                    } label: {
                        Image(systemName: "link.badge.plus")
                    }
                    .accessibilityLabel("Download from URL")
                    .accessibilityIdentifier("download-url-button")
                }
                #endif
            }
            .task {
                await loadFreeDict(forceRefresh: false)
            }
            .refreshable {
                await loadFreeDict(forceRefresh: true)
            }
            .sheet(isPresented: $showCustomURLSheet) {
                CustomURLDownloadSheet(store: store)
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 620, minHeight: 540, idealHeight: 640)
        #endif
    }

    private var catalogSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 14))
            TextField("Search dictionaries or languages", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .accessibilityIdentifier("catalog-search-field")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Catalog Search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        #if os(macOS)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        #else
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        #endif
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func loadFreeDict(forceRefresh: Bool) async {
        if !forceRefresh && freeDictItems.isEmpty {
            let cached = await FreeDictCatalogService.shared.cachedItems()
            if !cached.isEmpty {
                freeDictItems = cached
            }
        }
        isLoadingFreeDict = true
        freeDictError = nil
        defer { isLoadingFreeDict = false }

        do {
            freeDictItems = try await FreeDictCatalogService.shared.loadCatalog(forceRefresh: forceRefresh)
        } catch {
            if freeDictItems.isEmpty {
                freeDictError = error.localizedDescription
            }
        }
    }
}

// MARK: - Catalog Item Row

private struct CatalogItemRow: View {
    let item: CatalogDictionary
    let isInstalled: Bool
    let activeDownload: ActiveDownload?
    let onDownload: () -> Void
    let onCancel: () -> Void

    private var metadataLine: String {
        var parts: [String] = []
        if let entries = item.formattedEntryCount {
            parts.append(entries)
        }
        if let size = item.formattedSize {
            parts.append(size)
        }
        if let license = item.license, item.source == .featured {
            parts.append(license)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if item.isStable && item.source == .freeDict {
                            Text("Stable")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }

                    if item.source == .featured {
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }

                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }

                Spacer(minLength: 8)

                trailingControl
                    .fixedSize()
            }

            if let download = activeDownload {
                DownloadProgressBar(download: download, onCancel: onCancel)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var trailingControl: some View {
        if activeDownload != nil {
            Button(role: .cancel) {
                onCancel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel download")
        } else if isInstalled {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                Text("Installed")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.green.opacity(0.14), in: Capsule())
            .foregroundStyle(.green)
        } else {
            Button {
                onDownload()
            } label: {
                Text("Get")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(TheDictBrand.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(TheDictBrand.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Get \(item.title)")
            .accessibilityIdentifier("catalog-item-\(item.id)")
        }
    }
}

// MARK: - Shared Progress Views

struct DownloadProgressBar: View {
    let download: ActiveDownload
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let progress = download.phase.progress {
                ProgressView(value: progress)
                    .tint(TheDictBrand.accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(TheDictBrand.accent)
            }
            HStack {
                Text(download.phase.statusText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}

struct ActiveDownloadRow: View {
    let title: String
    let download: ActiveDownload
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
            DownloadProgressBar(download: download, onCancel: onCancel)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Custom URL Download Sheet

public struct CustomURLDownloadSheet: View {
    @Bindable var store: DictionaryStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""

    public init(store: DictionaryStore) {
        self.store = store
    }

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValidURL: Bool {
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return false
        }
        return true
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/dictionary.slob", text: $urlText)
                        .accessibilityIdentifier("custom-url-field")
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                } header: {
                    Text("Dictionary URL")
                } footer: {
                    Text("Enter a direct link to a .slob, .mdx, .ifo, .dsl, .dsl.dz, .thedict, or .zip archive.")
                }
            }
            .navigationTitle("Download from URL")
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download") {
                        store.startCustomURLDownload(urlString: trimmedURL)
                        dismiss()
                    }
                    .disabled(!isValidURL)
                    .accessibilityIdentifier("custom-url-confirm-button")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 220, idealHeight: 250)
        #endif
    }
}
