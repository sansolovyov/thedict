import SwiftUI
import TheDictCore

#if os(iOS)
/// Top-level iOS tabs (extensible for future sections like Flashcards or Settings).
public enum TheDictTab: Hashable, Sendable {
    case dictionary
    case scan
}
#endif

/// Example SwiftUI App entry point for iOS and macOS.
public struct TheDictSampleAppView: View {
    @State private var store: DictionaryStore?
    @State private var initError: String?
    #if os(iOS)
    @State private var selectedTab: TheDictTab = .dictionary
    #endif
    private let router: DeepLinkRouter

    public init(router: DeepLinkRouter = .shared) {
        self.router = router
    }

    public var body: some View {
        Group {
            if let store {
                #if os(iOS)
                TabView(selection: $selectedTab) {
                    DictionaryRootView(store: store, router: router)
                        .tabItem {
                            Label("Dictionary", systemImage: "book")
                        }
                        .tag(TheDictTab.dictionary)

                    ScannerTabView(
                        store: store,
                        isActive: selectedTab == .scan,
                        onOpenInDictionary: { word in
                            selectedTab = .dictionary
                            store.query = word
                            Task { await store.openWord(word) }
                        }
                    )
                    .tabItem {
                        Label("Scan", systemImage: "camera.viewfinder")
                    }
                    .tag(TheDictTab.scan)
                }
                .onChange(of: router.pendingRequest) { _, newRequest in
                    if newRequest != nil {
                        selectedTab = .dictionary
                    }
                }
                #else
                DictionaryRootView(store: store, router: router)
                #endif
            } else if let initError {
                ContentUnavailableView("Failed to Open Library", systemImage: "exclamationmark.triangle", description: Text(initError))
            } else {
                ProgressView()
            }
        }
        .tint(TheDictBrand.accent)
        .onOpenURL { url in
            #if os(iOS)
            selectedTab = .dictionary
            #endif
            _ = router.handle(url)
        }
        .task {
            guard store == nil else { return }
            do {
                let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                let dataDir = appSupport.appendingPathComponent("TheDict", isDirectory: true)
                let lib = try TheDictLibrary(dataDirectory: dataDir)
                store = DictionaryStore(library: lib)
            } catch {
                initError = error.localizedDescription
            }
        }
    }
}
