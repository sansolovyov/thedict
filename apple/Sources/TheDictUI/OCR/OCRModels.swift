import CoreGraphics
import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// A single word recognized on an image, with its bounding box normalized
/// in SwiftUI top-left coordinates (`0...1` along both axes).
public struct RecognizedWord: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let text: String
    /// Normalized bounding box in top-left image space (`x, y, width, height` in `0...1`).
    public let normalizedBox: CGRect
    public let confidence: Float
    public let lineIndex: Int

    public init(
        id: UUID = UUID(),
        text: String,
        normalizedBox: CGRect,
        confidence: Float = 1.0,
        lineIndex: Int = 0
    ) {
        self.id = id
        self.text = text
        self.normalizedBox = normalizedBox
        self.confidence = confidence
        self.lineIndex = lineIndex
    }
}

/// Complete OCR result for a single image.
public struct OCRDocument: Sendable {
    public let words: [RecognizedWord]
    /// Oriented image dimensions in pixels or points.
    public let imageSize: CGSize

    public init(words: [RecognizedWord], imageSize: CGSize) {
        self.words = words
        self.imageSize = imageSize
    }
}

/// Pure coordinate-conversion helpers for mapping Vision normalized rects onto SwiftUI views.
public enum OCRGeometry {
    /// Convert a Vision normalized bounding box (origin bottom-left, y up)
    /// into a top-left normalized rect (origin top-left, y down), clamped to `0...1`.
    public static func visionToTopLeft(_ visionRect: CGRect) -> CGRect {
        let minX = min(max(visionRect.minX, 0), 1)
        let maxX = min(max(visionRect.maxX, 0), 1)
        let minY = min(max(1.0 - visionRect.maxY, 0), 1)
        let maxY = min(max(1.0 - visionRect.minY, 0), 1)
        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Compute the rendered frame of an image scaled with `.aspectRatio(contentMode: .fit)`
    /// inside `containerSize`.
    public static func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let imageAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height

        let fittedSize: CGSize
        if imageAspect > containerAspect {
            let width = containerSize.width
            fittedSize = CGSize(width: width, height: width / imageAspect)
        } else {
            let height = containerSize.height
            fittedSize = CGSize(width: height * imageAspect, height: height)
        }

        let originX = (containerSize.width - fittedSize.width) * 0.5
        let originY = (containerSize.height - fittedSize.height) * 0.5
        return CGRect(origin: CGPoint(x: originX, y: originY), size: fittedSize)
    }

    /// Map a top-left normalized box (`0...1`) into view coordinates inside `containerSize`.
    public static func viewRect(
        forNormalizedBox box: CGRect,
        imageSize: CGSize,
        in containerSize: CGSize
    ) -> CGRect {
        let fitted = aspectFitRect(imageSize: imageSize, in: containerSize)
        guard fitted.width > 0, fitted.height > 0 else { return .zero }
        return CGRect(
            x: fitted.minX + box.minX * fitted.width,
            y: fitted.minY + box.minY * fitted.height,
            width: box.width * fitted.width,
            height: box.height * fitted.height
        )
    }
}

/// Tokenizes recognized OCR lines into individual lookup-worthy words (Latin, Cyrillic/Ukrainian, etc.).
public enum OCRTokenizer {
    private static let trimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\"“”«»()[]{}<>.,;:!?•·—–…"))

    /// Split a line of OCR text into `(word, range)` pairs, filtering out pure punctuation/numbers.
    public static func tokenizeLine(_ line: String) -> [(word: String, range: Range<String.Index>)] {
        guard !line.isEmpty else { return [] }

        var tokens: [(String, Range<String.Index>)] = []

        #if canImport(NaturalLanguage)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = line
        tokenizer.enumerateTokens(in: line.startIndex..<line.endIndex) { range, _ in
            let raw = String(line[range])
            let cleaned = raw.trimmingCharacters(in: trimSet)
            if isLookupWord(cleaned) {
                tokens.append((cleaned, range))
            }
            return true
        }
        #else
        var cursor = line.startIndex
        while cursor < line.endIndex {
            while cursor < line.endIndex && !isWordScalar(line[cursor]) {
                cursor = line.index(after: cursor)
            }
            let start = cursor
            while cursor < line.endIndex && isWordScalar(line[cursor]) {
                cursor = line.index(after: cursor)
            }
            if start < cursor {
                let raw = String(line[start..<cursor])
                let cleaned = raw.trimmingCharacters(in: trimSet)
                if isLookupWord(cleaned) {
                    tokens.append((cleaned, start..<cursor))
                }
            }
        }
        #endif

        return tokens
    }

    /// Match a transcript tapped in live camera mode to the best corresponding `RecognizedWord`
    /// in a frozen OCR document.
    public static func findBestMatchingWord(
        in words: [RecognizedWord],
        forTranscript transcript: String
    ) -> RecognizedWord? {
        guard !words.isEmpty else { return nil }
        let queryTokens = tokenizeLine(transcript).map { $0.word.lowercased() }
        guard !queryTokens.isEmpty else { return nil }

        // Exact token match first (prefer longer / more informative word if transcript had multiple)
        let preferredTokens = queryTokens.sorted { $0.count > $1.count }
        for target in preferredTokens {
            if let exact = words.first(where: { $0.text.lowercased() == target }) {
                return exact
            }
        }

        // Substring fallback (handles minor OCR punctuation/character variance between live & still capture)
        for target in preferredTokens where target.count >= 3 {
            if let partial = words.first(where: {
                let lower = $0.text.lowercased()
                return lower.contains(target) || target.contains(lower)
            }) {
                return partial
            }
        }

        return nil
    }

    private static func isLookupWord(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        return token.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    #if !canImport(NaturalLanguage)
    private static func isWordScalar(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            CharacterSet.letters.contains(scalar) ||
                scalar == "'" || scalar == "’" || scalar == "-"
        }
    }
    #endif
}
