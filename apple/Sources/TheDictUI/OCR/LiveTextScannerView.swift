#if os(iOS)
import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// Google Translate-style live camera text scanner backed by `VisionKit.DataScannerViewController`.
/// Supports both a dedicated shutter button ("Freeze") and direct tapping on highlighted text
/// to freeze the frame and immediately look up the tapped word in `PhotoOCRView`.
struct LiveTextScannerView: View {
    let isActive: Bool
    let onCapturedImage: (UIImage, String?) -> Void
    let onError: (String) -> Void

    @State private var captureRequestID: UUID?
    @State private var isCapturing = false
    @State private var isTorchOn = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var hasTorch: Bool = {
        AVCaptureDevice.default(for: .video)?.hasTorch ?? false
    }()

    var body: some View {
        ZStack {
            #if canImport(VisionKit)
            DataScannerRepresentable(
                isActive: isActive && !isCapturing,
                captureRequestID: captureRequestID,
                onCapturedImage: { image, transcript in
                    isCapturing = false
                    setTorch(false)
                    onCapturedImage(image, transcript)
                },
                onCaptureFailed: { message in
                    isCapturing = false
                    onError(message)
                }
            )
            .ignoresSafeArea(edges: .top)
            #else
            Color.black.ignoresSafeArea(edges: .top)
            #endif

            VStack(spacing: 0) {
                topOverlayBar
                Spacer()
                bottomControlBar
            }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                setTorch(false)
            }
        }
        .onDisappear {
            setTorch(false)
        }
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    setTorch(false)
                    onCapturedImage(image, nil)
                } else {
                    onError("Could not load the selected photo.")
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
                    setTorch(false)
                    onCapturedImage(image, nil)
                } else {
                    onError("Could not open image file.")
                }
            case .failure(let error):
                onError(error.localizedDescription)
            }
        }
    }

    private var topOverlayBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "text.viewfinder")
                    .font(.caption.weight(.semibold))
                Text("Point at text · Tap a word or capture")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)

            Spacer(minLength: 4)

            Menu {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Import Image File…", systemImage: "folder")
                }

                Button {
                    if let image = UIPasteboard.general.image {
                        setTorch(false)
                        onCapturedImage(image, nil)
                    } else {
                        onError("No image found in the clipboard.")
                    }
                } label: {
                    Label("Paste Image", systemImage: "doc.on.clipboard")
                }
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.system(size: 26))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("More Import Options")
            .accessibilityIdentifier("scanner-more-menu")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var bottomControlBar: some View {
        HStack(spacing: 36) {
            PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                VStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 48, height: 48)
                        .background(.ultraThinMaterial, in: Circle())
                    Text("Photos")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.white)
            }
            .environment(\.colorScheme, .dark)
            .accessibilityLabel("Choose Photo")
            .accessibilityIdentifier("scanner-photos-button")

            Button {
                guard !isCapturing else { return }
                isCapturing = true
                captureRequestID = UUID()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(.white, lineWidth: 4)
                        .frame(width: 74, height: 74)
                    Circle()
                        .fill(isCapturing ? Color.white.opacity(0.6) : Color.white)
                        .frame(width: 60, height: 60)
                    if isCapturing {
                        ProgressView()
                            .tint(.black)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isCapturing)
            .accessibilityLabel("Capture and Scan Text")
            .accessibilityIdentifier("scanner-shutter-button")

            Button {
                setTorch(!isTorchOn)
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 48, height: 48)
                        .background(
                            isTorchOn
                                ? AnyShapeStyle(Color.yellow.opacity(0.85))
                                : AnyShapeStyle(.ultraThinMaterial),
                            in: Circle()
                        )
                    Text("Light")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(isTorchOn ? .black : .white)
            }
            .buttonStyle(.plain)
            .disabled(!hasTorch)
            .opacity(hasTorch ? 1.0 : 0.35)
            .environment(\.colorScheme, .dark)
            .accessibilityLabel(isTorchOn ? "Turn Off Flashlight" : "Turn On Flashlight")
            .accessibilityIdentifier("scanner-torch-button")
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func setTorch(_ enabled: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            isTorchOn = false
            return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
            isTorchOn = enabled
        } catch {
            isTorchOn = false
        }
    }
}

#if canImport(VisionKit)
@MainActor
private struct DataScannerRepresentable: UIViewControllerRepresentable {
    let isActive: Bool
    let captureRequestID: UUID?
    let onCapturedImage: (UIImage, String?) -> Void
    let onCaptureFailed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onCapturedImage: onCapturedImage,
            onCaptureFailed: onCaptureFailed
        )
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .balanced,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.onCapturedImage = onCapturedImage
        context.coordinator.onCaptureFailed = onCaptureFailed

        if isActive {
            if !controller.isScanning && DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                try? controller.startScanning()
            }
        } else {
            if controller.isScanning {
                controller.stopScanning()
            }
        }

        if let reqId = captureRequestID, reqId != context.coordinator.lastHandledCaptureID {
            context.coordinator.lastHandledCaptureID = reqId
            context.coordinator.captureFrame(from: controller, tappedTranscript: nil)
        }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        if controller.isScanning {
            controller.stopScanning()
        }
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCapturedImage: (UIImage, String?) -> Void
        var onCaptureFailed: (String) -> Void
        var lastHandledCaptureID: UUID?
        private var isCaptureInFlight = false

        init(
            onCapturedImage: @escaping (UIImage, String?) -> Void,
            onCaptureFailed: @escaping (String) -> Void
        ) {
            self.onCapturedImage = onCapturedImage
            self.onCaptureFailed = onCaptureFailed
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard case .text(let text) = item else { return }
            captureFrame(from: dataScanner, tappedTranscript: text.transcript)
        }

        func captureFrame(from controller: DataScannerViewController, tappedTranscript: String?) {
            guard !isCaptureInFlight else { return }
            isCaptureInFlight = true
            Task { @MainActor in
                defer { self.isCaptureInFlight = false }
                do {
                    let photo = try await controller.capturePhoto()
                    controller.stopScanning()
                    self.onCapturedImage(photo, tappedTranscript)
                } catch {
                    self.onCaptureFailed("Failed to capture frame: \(error.localizedDescription)")
                }
            }
        }
    }
}
#endif
#endif
