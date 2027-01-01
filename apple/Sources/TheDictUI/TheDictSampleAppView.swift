import SwiftUI
import TheDictCore

#if os(iOS)
/// Top-level iOS tabs (extensible for future sections like Flashcards or Settings).
public enum TheDictTab: Hashable, Sendable {
    case dictionary
    case scan
}
#endif

/// Shared app-level holder for the single `DictionaryStore` instance across scenes
/// (e.g. macOS `WindowGroup` and `Settings`).
@MainActor
@Observable
public final class TheDictAppModel {
    public private(set) var store: DictionaryStore?
    public private(set) var initError: String?

    public init() {}

    public func ensureLoaded() {
        guard store == nil, initError == nil else { return }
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

/// Example SwiftUI App entry point for iOS and macOS.
public struct TheDictSampleAppView: View {
    @State private var ownedAppModel: TheDictAppModel?
    private let externalAppModel: TheDictAppModel?
    #if os(iOS)
    @State private var selectedTab: TheDictTab = .dictionary
    #endif
    private let router: DeepLinkRouter

    public init(router: DeepLinkRouter = .shared) {
        self._ownedAppModel = State(initialValue: TheDictAppModel())
        self.externalAppModel = nil
        self.router = router
    }

    public init(appModel: TheDictAppModel, router: DeepLinkRouter = .shared) {
        self._ownedAppModel = State(initialValue: nil)
        self.externalAppModel = appModel
        self.router = router
    }

    private var appModel: TheDictAppModel {
        externalAppModel ?? ownedAppModel!
    }

    public var body: some View {
        Group {
            if let store = appModel.store {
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
            } else if let initError = appModel.initError {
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
            appModel.ensureLoaded()
        }
    }
}
