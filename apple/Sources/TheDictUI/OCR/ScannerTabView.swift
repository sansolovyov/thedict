#if os(iOS)
import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// Root view for the iOS "Scan" tab.
/// Routes between Live Camera (`DataScannerViewController`), Frozen/Imported Photo OCR (`PhotoOCRView`),
/// and a graceful Photo-import fallback on unsupported devices (e.g., Simulator) or denied camera permission.
public struct ScannerTabView: View {
    @Bindable private var store: DictionaryStore
    private let isActive: Bool
    private let onOpenInDictionary: (String) -> Void

    @State private var frozenImage: UIImage?
    @State private var initialTranscript: String?
    @State private var cameraAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var scannerError: String?

    public init(
        store: DictionaryStore,
        isActive: Bool,
        onOpenInDictionary: @escaping (String) -> Void
    ) {
        self.store = store
        self.isActive = isActive
        self.onOpenInDictionary = onOpenInDictionary
    }

    private var isLiveCameraSupported: Bool {
        #if canImport(VisionKit)
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        #else
        false
        #endif
    }

    private var canUseLiveCamera: Bool {
        isLiveCameraSupported && (cameraAuthStatus == .authorized || cameraAuthStatus == .notDetermined)
    }

    public var body: some View {
        Group {
            if let image = frozenImage {
                PhotoOCRView(
                    store: store,
                    image: image,
                    initialTranscript: initialTranscript,
                    canReturnToCamera: canUseLiveCamera,
                    onReturnToCamera: {
                        frozenImage = nil
                        initialTranscript = nil
                    },
                    onReplaceImage: { newImage in
                        initialTranscript = nil
                        frozenImage = newImage
                    },
                    onOpenInDictionary: onOpenInDictionary
                )
            } else if canUseLiveCamera {
                LiveTextScannerView(
                    isActive: isActive,
                    onCapturedImage: { image, transcript in
                        initialTranscript = transcript
                        frozenImage = image
                    },
                    onError: { message in
                        scannerError = message
                    }
                )
            } else {
                photoFallbackView
            }
        }
        .task(id: isActive) {
            guard isActive else { return }
            cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if cameraAuthStatus == .notDetermined && isLiveCameraSupported {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                cameraAuthStatus = granted ? .authorized : .denied
            }
        }
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    initialTranscript = nil
                    frozenImage = image
                } else {
                    scannerError = "Could not load the selected photo."
                }
                pickedPhotoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                    initialTranscript = nil
                    frozenImage = image
                } else {
                    scannerError = "Could not open the selected image file."
                }
            case .failure(let error):
                scannerError = error.localizedDescription
            }
        }
        .dropDestination(for: Data.self) { items, _ in
            guard let data = items.first, let image = UIImage(data: data) else { return false }
            initialTranscript = nil
            frozenImage = image
            return true
        }
        .alert("Scanner", isPresented: Binding(
            get: { scannerError != nil },
            set: { if !$0 { scannerError = nil } }
        )) {
            Button("OK", role: .cancel) { scannerError = nil }
        } message: {
            Text(scannerError ?? "")
        }
    }

    private var photoFallbackView: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: cameraAuthStatus == .denied || cameraAuthStatus == .restricted
                  ? "camera.badge.ellipsis"
                  : "text.viewfinder")
                .font(.system(size: 50))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                Text("Scan Text from Photo")
                    .font(.title3.weight(.semibold))

                if cameraAuthStatus == .denied || cameraAuthStatus == .restricted {
                    Text("Camera access is turned off. You can enable it in Settings, or pick a photo or screenshot to look up words offline.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                } else {
                    Text("Live camera scanning is unavailable on this device. Choose a photo, screenshot, or image file to tap and look up words offline.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
            }

            VStack(spacing: 10) {
                PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                    Label("Choose Photo or Screenshot", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("fallback-choose-photo-button")

                HStack(spacing: 10) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Files", systemImage: "folder")
                            .frame(maxWidth: 124)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("fallback-import-file-button")

                    Button {
                        if let image = UIPasteboard.general.image {
                            initialTranscript = nil
                            frozenImage = image
                        } else {
                            scannerError = "No image found in the clipboard."
                        }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: 124)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("fallback-paste-image-button")
                }

                if cameraAuthStatus == .denied || cameraAuthStatus == .restricted {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open iOS Settings", systemImage: "gear")
                            .font(.footnote)
                    }
                    .padding(.top, 6)
                    .accessibilityIdentifier("fallback-open-settings-button")
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
