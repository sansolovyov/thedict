import SwiftUI
import TheDictCore
import TheDictUI

/// Example SwiftUI App entry point for iOS and macOS.
public struct TheDictSampleAppView: View {
    @State private var store: DictionaryStore?
    @State private var initError: String?

    public init() {}

    public var body: some View {
        Group {
            if let store {
                DictionaryRootView(store: store)
            } else if let initError {
                ContentUnavailableView("Failed to Open Library", systemImage: "exclamationmark.triangle", description: Text(initError))
            } else {
                ProgressView()
            }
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
