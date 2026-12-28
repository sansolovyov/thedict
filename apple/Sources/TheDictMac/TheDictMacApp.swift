import SwiftUI
import TheDictUI

@main
struct TheDictMacApp: App {
    var body: some Scene {
        WindowGroup("TheDict") {
            TheDictSampleAppView()
                .frame(minWidth: 720, minHeight: 480)
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 680)
        #endif
    }
}
