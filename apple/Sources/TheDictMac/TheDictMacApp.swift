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
    @State private var appModel = TheDictAppModel()

    var body: some Scene {
        WindowGroup("TheDict") {
            TheDictSampleAppView(appModel: appModel, router: .shared)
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
        .commands {
            CommandMenu("Dictionaries") {
                Button("Browse Dictionary Catalog…") {
                    DeepLinkRouter.shared.enqueueCommand(.browseCatalog)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("Manage Dictionaries…") {
                    DeepLinkRouter.shared.enqueueCommand(.manageDictionaries)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Divider()

                Button("Download from URL…") {
                    DeepLinkRouter.shared.enqueueCommand(.downloadFromURL)
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])

                Button("Import Dictionary File…") {
                    DeepLinkRouter.shared.enqueueCommand(.importFile)
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                Button("Bookmarks") {
                    DeepLinkRouter.shared.enqueueCommand(.showBookmarks)
                }
                .keyboardShortcut("b", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Button("Find Word") {
                    DeepLinkRouter.shared.enqueueCommand(.focusSearch)
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Focus Search Bar") {
                    DeepLinkRouter.shared.enqueueCommand(.focusSearch)
                }
                .keyboardShortcut("l", modifiers: .command)
            }
        }
        #endif

        #if os(macOS)
        Settings {
            Group {
                if let store = appModel.store {
                    TheDictSettingsView(store: store)
                } else if let initError = appModel.initError {
                    ContentUnavailableView(
                        "Failed to Open Library",
                        systemImage: "exclamationmark.triangle",
                        description: Text(initError)
                    )
                } else {
                    ProgressView()
                }
            }
            .tint(TheDictBrand.accent)
            .task {
                appModel.ensureLoaded()
                if let store = appModel.store {
                    await store.ensureInitialStateLoaded()
                }
            }
        }
        #endif
    }
}
