import Foundation
import SwiftUI

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif

/// Controls how the iOS app handles clipboard text when returning to the foreground.
public enum ClipboardAutoLookupMode: String, CaseIterable, Sendable, Codable {
    case off
    case banner
    case autoOpen

    public var label: String {
        switch self {
        case .off: return "Off"
        case .banner: return "Show Banner"
        case .autoOpen: return "Auto-Open"
        }
    }

    public var summary: String {
        switch self {
        case .off:
            return "Never read the clipboard automatically. Use the Paste button instead."
        case .banner:
            return "Show a quick “Look up” banner when you return with a copied word."
        case .autoOpen:
            return "Immediately open the dictionary entry for a copied word on launch."
        }
    }
}

/// Validates and cleans clipboard text so we only offer dictionary lookups for short words/phrases,
/// never URLs, code snippets, or multi-line paragraphs.
public enum ClipboardSanitizer {
    public static let maxLength = 80
    public static let maxWordCount = 5

    private static let trimCharacterSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\"'“”‘’«»`()[]{}<>.,;:!?"))

    public static func extractLookupWord(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= maxLength else { return nil }

        // Reject multi-line text
        if trimmed.rangeOfCharacter(from: .newlines) != nil {
            return nil
        }

        // Reject URLs and email-like strings
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") ||
            lower.hasPrefix("https://") ||
            lower.hasPrefix("thedict://") ||
            lower.hasPrefix("mailto:") ||
            lower.hasPrefix("www.") {
            return nil
        }

        let cleaned = trimmed.trimmingCharacters(in: trimCharacterSet)
        guard !cleaned.isEmpty, cleaned.count <= maxLength else { return nil }

        let words = cleaned.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty, words.count <= maxWordCount else { return nil }

        // Must contain at least one letter
        guard cleaned.rangeOfCharacter(from: .letters) != nil else { return nil }

        return words.joined(separator: " ")
    }
}

#if os(iOS)
/// Zero-prompt iOS 16+ `UIPasteControl` button that reads plain text from the pasteboard
/// without triggering the system "Allow Paste from Other Apps" alert.
public struct SystemPasteButton: UIViewRepresentable {
    private let onPaste: @MainActor (String) -> Void

    public init(onPaste: @escaping @MainActor (String) -> Void) {
        self.onPaste = onPaste
    }

    public func makeUIView(context: Context) -> PasteControlHostView {
        let host = PasteControlHostView(onPaste: onPaste)
        return host
    }

    public func updateUIView(_ uiView: PasteControlHostView, context: Context) {
        uiView.onPaste = onPaste
    }

    public final class PasteControlHostView: UIView {
        var onPaste: @MainActor (String) -> Void
        private let pasteControl: UIPasteControl

        init(onPaste: @escaping @MainActor (String) -> Void) {
            self.onPaste = onPaste
            let config = UIPasteControl.Configuration()
            config.displayMode = .iconOnly
            config.cornerStyle = .capsule
            config.baseForegroundColor = .secondaryLabel
            config.baseBackgroundColor = .clear
            self.pasteControl = UIPasteControl(configuration: config)
            super.init(frame: .zero)

            self.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
                UTType.plainText.identifier,
                UTType.utf8PlainText.identifier,
                UTType.text.identifier,
            ])
            pasteControl.target = self
            pasteControl.translatesAutoresizingMaskIntoConstraints = false
            pasteControl.isAccessibilityElement = true
            pasteControl.accessibilityIdentifier = "paste-lookup-button"
            pasteControl.accessibilityLabel = "Paste and Look Up"

            addSubview(pasteControl)
            NSLayoutConstraint.activate([
                pasteControl.leadingAnchor.constraint(equalTo: leadingAnchor),
                pasteControl.trailingAnchor.constraint(equalTo: trailingAnchor),
                pasteControl.topAnchor.constraint(equalTo: topAnchor),
                pasteControl.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        public override var intrinsicContentSize: CGSize {
            CGSize(width: 28, height: 28)
        }

        public override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
            itemProviders.contains { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ||
                    provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) ||
                    provider.canLoadObject(ofClass: NSString.self)
            }
        }

        public override func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
                return
            }
            let callback = onPaste
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let text = object as? String else { return }
                Task { @MainActor in
                    callback(text)
                }
            }
        }
    }
}

/// Concise onboarding sheet explaining how to disable iOS's repeated
/// "thedict would like to paste from [App]" system prompt.
public struct ClipboardOnboardingSheet: View {
    @Bindable var store: DictionaryStore
    @Environment(\.dismiss) private var dismiss
    @State private var didTriggerPermissionCheck = false

    public init(store: DictionaryStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Zero-Prompt Paste Button", systemImage: "doc.on.clipboard")
                            .font(.headline)
                        Text("Tap the Paste icon inside the search bar anytime to look up a copied word immediately — iOS never asks for permission when you tap it.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Picker("On App Open", selection: Binding(
                        get: { store.clipboardAutoLookupMode },
                        set: { store.clipboardAutoLookupMode = $0 }
                    )) {
                        ForEach(ClipboardAutoLookupMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("clipboard-mode-picker")

                    Text(store.clipboardAutoLookupMode.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Automatic Clipboard Lookup")
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("If iOS shows “Allow Paste from Other Apps” when returning to \(TheDictBrand.wordmark), you can turn off that popup once in Settings:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        stepRow(number: "1", text: "Open Settings → TheDict using the button below.")
                        stepRow(number: "2", text: "Tap Paste from Other Apps.")
                        stepRow(number: "3", text: "Select Allow.")
                    }
                    .padding(.vertical, 4)

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open iOS Settings", systemImage: "gear")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("open-ios-settings-button")

                    Button {
                        _ = UIPasteboard.general.string
                        didTriggerPermissionCheck = true
                    } label: {
                        Label(
                            didTriggerPermissionCheck
                                ? "Permission Requested — Now Open Settings"
                                : "Don’t See “Paste from Other Apps” in Settings?",
                            systemImage: "questionmark.circle"
                        )
                        .font(.footnote)
                    }
                    .accessibilityIdentifier("trigger-paste-prompt-button")
                } header: {
                    Text("Remove iOS Paste Popup")
                } footer: {
                    Text("iOS only reveals “Paste from Other Apps” in Settings after an app checks the clipboard at least once.")
                }
            }
            .navigationTitle("Clipboard & Quick Lookup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        store.hasSeenClipboardOnboarding = true
                        dismiss()
                    }
                }
            }
        }
    }

    private func stepRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(TheDictBrand.accent.opacity(0.16), in: Circle())
                .foregroundStyle(TheDictBrand.accent)
            Text(text)
                .font(.subheadline)
        }
    }
}
#endif
