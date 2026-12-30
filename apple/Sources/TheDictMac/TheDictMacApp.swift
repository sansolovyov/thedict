import SwiftUI
import TheDictUI

#if os(macOS)
import AppKit

@MainActor
final class TheDictMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    /// macOS Services handler (`NSServices` -> `lookupSelection`).
    /// Triggered via right-click -> Services -> "Look Up in thedict" in any macOS app.
    @objc func lookupSelection(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let raw = pboard.string(forType: .string) else { return }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        DeepLinkRouter.shared.enqueueLookup(word: cleaned)
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif

@main
struct TheDictMacApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(TheDictMacAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        WindowGroup("TheDict") {
            TheDictSampleAppView(router: .shared)
                .frame(minWidth: 720, minHeight: 480)
                #if os(macOS)
                .handlesExternalEvents(preferring: Set(arrayLiteral: "*"), allowing: Set(arrayLiteral: "*"))
                .onOpenURL { url in
                    if DeepLinkRouter.shared.handle(url) {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 680)
        .handlesExternalEvents(matching: Set(arrayLiteral: "*"))
        #endif
    }
}
