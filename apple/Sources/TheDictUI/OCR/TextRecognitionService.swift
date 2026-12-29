#if canImport(Vision)
import CoreGraphics
import Foundation
import ImageIO
import Vision
#if canImport(UIKit)
import UIKit
#endif

/// Offline Vision-based text recognition service supporting multi-language auto-detection
/// (including Latin and Cyrillic/Ukrainian) with per-word bounding boxes.
public enum TextRecognitionService {
    /// Run accurate offline OCR on a `CGImage` with explicit EXIF orientation.
    public static func recognize(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) async throws -> OCRDocument {
        let orientedSize = Self.orientedSize(of: cgImage, orientation: orientation)

        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(
                cgImage: cgImage,
                orientation: orientation,
                options: [:]
            )
            try handler.perform([request])

            let observations = request.results ?? []
            var words: [RecognizedWord] = []
            words.reserveCapacity(observations.count * 4)

            for (lineIndex, observation) in observations.enumerated() {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let lineText = candidate.string
                let tokens = OCRTokenizer.tokenizeLine(lineText)

                for (word, range) in tokens {
                    let visionBox: CGRect
                    if let rectObs = try? candidate.boundingBox(for: range) {
                        visionBox = rectObs.boundingBox
                    } else {
                        visionBox = observation.boundingBox
                    }

                    let normalizedBox = OCRGeometry.visionToTopLeft(visionBox)
                    guard normalizedBox.width > 0.001, normalizedBox.height > 0.001 else { continue }

                    words.append(
                        RecognizedWord(
                            text: word,
                            normalizedBox: normalizedBox,
                            confidence: candidate.confidence,
                            lineIndex: lineIndex
                        )
                    )
                }
            }

            return OCRDocument(words: words, imageSize: orientedSize)
        }.value
    }

    #if canImport(UIKit)
    /// Convenience overload for `UIImage` that respects EXIF orientation automatically.
    public static func recognize(uiImage: UIImage) async throws -> OCRDocument {
        if let cgImage = uiImage.cgImage {
            let orientation = CGImagePropertyOrientation(uiImage.imageOrientation)
            return try await recognize(cgImage: cgImage, orientation: orientation)
        }

        // Fallback for CIImage-backed UIImages: render into an upright CGImage.
        let renderer = UIGraphicsImageRenderer(size: uiImage.size)
        let rendered = renderer.image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: uiImage.size))
        }
        guard let cgImage = rendered.cgImage else {
            return OCRDocument(words: [], imageSize: uiImage.size)
        }
        return try await recognize(cgImage: cgImage, orientation: .up)
    }
    #endif

    private static func orientedSize(
        of cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> CGSize {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return CGSize(width: h, height: w)
        default:
            return CGSize(width: w, height: h)
        }
    }
}

#if canImport(UIKit)
private extension CGImagePropertyOrientation {
    init(_ uiOrientation: UIImage.Orientation) {
        switch uiOrientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
#endif
#endif
