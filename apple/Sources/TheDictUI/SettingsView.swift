import SwiftUI
import TheDictCore

/// Dedicated Settings UI for Sync, iOS Clipboard & Quick Lookup, and About.
///
/// - On macOS: hosted inside the native `Settings` scene (`⌘,`) with grouped form styling.
/// - On iOS: presented as a sheet from the header Settings button with a `NavigationStack` and `Done` button.
public struct TheDictSettingsView: View {
    @Bindable private var store: DictionaryStore
    #if os(iOS)
    private let onRequestClipboardGuide: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var showClipboardOnboarding = false

    public init(
        store: DictionaryStore,
        onRequestClipboardGuide: (() -> Void)? = nil
    ) {
        self.store = store
        self.onRequestClipboardGuide = onRequestClipboardGuide
    }
    #else
    public init(store: DictionaryStore) {
        self.store = store
    }
    #endif

    private var canSyncNow: Bool {
        guard store.syncProvider != .off else { return false }
        switch store.syncStatus {
        case .disabled, .unavailable:
            return false
        case .idle, .syncing, .error:
            return true
        }
    }

    public var body: some View {
        #if os(macOS)
        settingsForm
            .formStyle(.grouped)
            .frame(minWidth: 460, idealWidth: 480, minHeight: 280)
        #else
        NavigationStack {
            settingsForm
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .sheet(isPresented: $showClipboardOnboarding) {
            ClipboardOnboardingSheet(store: store)
        }
        #endif
    }

    private var settingsForm: some View {
        Form {
            syncSection

            #if os(iOS)
            clipboardSection
            #endif

            aboutSection
        }
    }

    private var syncSection: some View {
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

            if case .unavailable(let reason) = store.syncStatus {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("sync-unavailable-message")
            } else {
                HStack {
                    Text(store.syncStatus.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if canSyncNow {
                        Button("Sync Now") {
                            Task { await store.syncNow() }
                        }
                        .font(.caption.weight(.medium))
                        .disabled(store.syncStatus == .syncing)
                    }
                }
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("Syncs history, bookmarks, notes, and groups. Dictionary files remain stored locally.")
        }
    }

    #if os(iOS)
    private var clipboardSection: some View {
        Section {
            Picker("On App Open", selection: Binding(
                get: { store.clipboardAutoLookupMode },
                set: { newMode in
                    let wasOff = store.clipboardAutoLookupMode == .off
                    store.clipboardAutoLookupMode = newMode
                    if wasOff && newMode != .off && !store.hasSeenClipboardOnboarding {
                        openClipboardGuide()
                    }
                }
            )) {
                ForEach(ClipboardAutoLookupMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .accessibilityIdentifier("settings-clipboard-mode-picker")

            Button {
                openClipboardGuide()
            } label: {
                Label("Remove iOS Paste Popup…", systemImage: "doc.on.clipboard")
            }
            .accessibilityIdentifier("paste-onboarding-button")
        } header: {
            Text("Clipboard & Quick Lookup")
        } footer: {
            Text(store.clipboardAutoLookupMode.summary)
        }
    }

    private func openClipboardGuide() {
        if let onRequestClipboardGuide {
            onRequestClipboardGuide()
        } else {
            showClipboardOnboarding = true
        }
    }
    #endif

    private var aboutSection: some View {
        Section {
            HStack(spacing: 12) {
                Text("ї")
                    .font(.system(size: 26, weight: .regular, design: .serif))
                    .foregroundStyle(TheDictBrand.accent)
                    .frame(width: 36, height: 36)
                    .background(
                        TheDictBrand.accent.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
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
}
