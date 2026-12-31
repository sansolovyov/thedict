#if os(iOS)
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Interactive frozen-photo / imported-image OCR viewer.
/// Runs offline `Vision.VNRecognizeTextRequest` and renders tappable word boxes over a
/// pinch-to-zoom, pannable image canvas with a lightweight bottom-sheet word preview.
struct PhotoOCRView: View {
    @Bindable var store: DictionaryStore
    let image: UIImage
    let initialTranscript: String?
    let canReturnToCamera: Bool
    let onReturnToCamera: () -> Void
    let onReplaceImage: (UIImage) -> Void
    let onOpenInDictionary: (String) -> Void

    @State private var document: OCRDocument?
    @State private var isRecognizing = false
    @State private var recognitionError: String?
    @State private var selectedWord: RecognizedWord?
    @State private var showWordBoxes = true

    // Zoom & pan state
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    // Image replacement pickers
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false

    private var imageTaskID: ObjectIdentifier {
        ObjectIdentifier(image)
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topToolbar
                Divider()
                imageCanvas
            }
        }
        .task(id: imageTaskID) {
            await runRecognition()
        }
        .sheet(item: $selectedWord) { word in
            OCRWordPreviewSheet(
                store: store,
                word: word.text,
                onOpenInDictionary: { targetWord in
                    selectedWord = nil
                    onOpenInDictionary(targetWord)
                },
                onDismiss: {
                    selectedWord = nil
                }
            )
            .presentationDetents([.fraction(0.42), .medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationDragIndicator(.visible)
        }
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let newImage = UIImage(data: data) {
                    resetTransform()
                    selectedWord = nil
                    onReplaceImage(newImage)
                }
                pickedPhotoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let newImage = UIImage(data: data) {
                    resetTransform()
                    selectedWord = nil
                    onReplaceImage(newImage)
                }
            }
        }
        .dropDestination(for: Data.self) { items, _ in
            guard let data = items.first, let newImage = UIImage(data: data) else { return false }
            resetTransform()
            selectedWord = nil
            onReplaceImage(newImage)
            return true
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            Button {
                selectedWord = nil
                onReturnToCamera()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: canReturnToCamera ? "camera" : "xmark")
                        .font(.system(size: 14, weight: .semibold))
                    Text(canReturnToCamera ? "Camera" : "Clear")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.65), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ocr-retake-button")

            Spacer(minLength: 4)

            statusBadge

            Spacer(minLength: 4)

            Button {
                showWordBoxes.toggle()
            } label: {
                Image(systemName: showWordBoxes ? "viewfinder.circle.fill" : "viewfinder.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(showWordBoxes ? TheDictBrand.accent : .secondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showWordBoxes ? "Hide Word Highlights" : "Show Word Highlights")
            .accessibilityIdentifier("ocr-toggle-boxes-button")

            PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 18))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose Another Photo")
            .accessibilityIdentifier("ocr-pick-photo-button")

            Menu {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Import Image File…", systemImage: "folder")
                }

                Button {
                    if let pasted = UIPasteboard.general.image {
                        resetTransform()
                        selectedWord = nil
                        onReplaceImage(pasted)
                    }
                } label: {
                    Label("Paste Image", systemImage: "doc.on.clipboard")
                }

                if scale > 1.01 || offset != .zero {
                    Divider()
                    Button {
                        withAnimation(.spring(duration: 0.25)) {
                            resetTransform()
                        }
                    } label: {
                        Label("Reset Zoom", systemImage: "arrow.counterclockwise")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More Photo Actions")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if isRecognizing {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Recognizing…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } else if let error = recognitionError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        } else if let doc = document {
            Text(doc.words.isEmpty ? "No text found" : "\(doc.words.count) words · tap any")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var imageCanvas: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let imageSize = document?.imageSize ?? image.size

            ZStack {
                Color(uiColor: .secondarySystemBackground)

                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: containerSize.width, height: containerSize.height)

                    if let doc = document {
                        ForEach(doc.words) { word in
                            let rect = OCRGeometry.viewRect(
                                forNormalizedBox: word.normalizedBox,
                                imageSize: imageSize,
                                in: containerSize
                            )
                            let isSelected = selectedWord?.id == word.id

                            Button {
                                selectedWord = word
                            } label: {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? TheDictBrand.accent.opacity(0.32)
                                            : (showWordBoxes ? Color.yellow.opacity(0.18) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(
                                                isSelected
                                                    ? TheDictBrand.accent
                                                    : (showWordBoxes ? TheDictBrand.accent.opacity(0.45) : Color.clear),
                                                lineWidth: isSelected ? 2 : 1
                                            )
                                    )
                                    .frame(
                                        width: max(rect.width + 4, 20),
                                        height: max(rect.height + 4, 20)
                                    )
                            }
                            .buttonStyle(.plain)
                            .position(x: rect.midX, y: rect.midY)
                            .accessibilityLabel(word.text)
                        }
                    }
                }
                .scaleEffect(scale)
                .offset(offset)
                .gesture(magnifyGesture)
                .simultaneousGesture(dragGesture)
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.25)) {
                        if scale > 1.05 {
                            resetTransform()
                        } else {
                            scale = 2.2
                            lastScale = 2.2
                        }
                    }
                }
            }
            .clipped()
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = lastScale * value.magnification
                scale = min(max(next, 1.0), 5.0)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.02 {
                    withAnimation(.spring(duration: 0.2)) {
                        resetTransform()
                    }
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard scale > 1.01 else { return }
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                guard scale > 1.01 else { return }
                lastOffset = offset
            }
    }

    private func resetTransform() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }

    private func runRecognition() async {
        isRecognizing = true
        recognitionError = nil
        document = nil
        defer { isRecognizing = false }

        do {
            #if canImport(Vision)
            let result = try await TextRecognitionService.recognize(uiImage: image)
            document = result
            if let transcript = initialTranscript,
               !transcript.isEmpty,
               let match = OCRTokenizer.findBestMatchingWord(in: result.words, forTranscript: transcript) {
                selectedWord = match
            }
            #else
            recognitionError = "Vision OCR is unavailable on this platform."
            #endif
        } catch {
            recognitionError = error.localizedDescription
        }
    }
}
#endif
