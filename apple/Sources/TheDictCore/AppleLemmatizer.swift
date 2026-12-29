import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Zero-bundle-size offline lemmatizer backed by Apple's `NaturalLanguage.NLTagger(.lemma)`.
/// Used as a platform fallback when core `.lemma` packs and built-in rules find no match.
public enum AppleLemmatizer {
    /// Return 0–2 candidate lemmas for `query` (excluding `query` itself).
    public static func lemmas(for query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !trimmed.contains("*"), !trimmed.contains("?") else {
            return []
        }

        #if canImport(NaturalLanguage)
        var results: [String] = []
        let lowerInput = trimmed.lowercased()

        func appendIfDistinct(_ candidate: String) {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.lowercased() != lowerInput else { return }
            if !results.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                results.append(clean)
            }
        }

        // Single-word lemmatization
        if !trimmed.contains(" ") {
            if let lem = tagSingleWord(trimmed) {
                appendIfDistinct(lem)
            }
            return results
        }

        // Phrasal head-word lemmatization for 2-3 word expressions (e.g. "gave up" -> "give up")
        if let firstSpace = trimmed.firstIndex(of: " ") {
            let head = String(trimmed[..<firstSpace])
            let tail = String(trimmed[firstSpace...])
            if let lem = tagSingleWord(head) {
                appendIfDistinct(lem + tail)
            }
        }
        return results
        #else
        return []
        #endif
    }

    #if canImport(NaturalLanguage)
    private static func tagSingleWord(_ word: String) -> String? {
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = word
        let (tag, _) = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma)
        guard let raw = tag?.rawValue, !raw.isEmpty else { return nil }
        return raw
    }
    #endif
}
