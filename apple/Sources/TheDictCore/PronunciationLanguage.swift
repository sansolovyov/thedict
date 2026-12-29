import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Per-dictionary user preference for offline TTS pronunciation.
public enum PronunciationVoicePreference: Codable, Hashable, Sendable {
    case auto
    case disabled
    case language(String)
    case voice(identifier: String, language: String)

    public var isDisabled: Bool {
        if case .disabled = self { return true }
        return false
    }

    public var languageCode: String? {
        switch self {
        case .auto, .disabled: return nil
        case .language(let code): return code
        case .voice(_, let code): return code
        }
    }

    public var voiceIdentifier: String? {
        if case .voice(let id, _) = self { return id }
        return nil
    }
}

/// Pure, thread-safe helpers for audio resource detection and 4-tier TTS language resolution.
public enum PronunciationLanguage {
    public static let audioResourceExtensions: Set<String> = [
        "mp3", "wav", "m4a", "aac", "caf", "aiff", "aif", "ogg", "spx",
    ]

    public static let nativeAVAudioExtensions: Set<String> = [
        "mp3", "wav", "m4a", "aac", "caf", "aiff", "aif",
    ]

    /// Returns `true` if `url` is a `thedict-res://` URL pointing to an audio resource.
    public static func isAudioResourceURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "thedict-res" else { return false }
        let ext = url.pathExtension.lowercased()
        return audioResourceExtensions.contains(ext)
    }

    /// Returns `true` if `path` has an audio extension supported natively by `AVAudioPlayer`.
    public static func isNativeAudioFormat(path: String) -> Bool {
        let clean = path.split(separator: "?").first.map(String.init) ?? path
        let ext = (clean as NSString).pathExtension.lowercased()
        return nativeAVAudioExtensions.contains(ext)
    }

    /// Parse `thedict-res://<dict_id>/<resource_path>` into `(dictId, resourcePath)`.
    public static func parseResourceURL(_ url: URL) -> (dictId: String, path: String)? {
        guard url.scheme?.lowercased() == "thedict-res",
              let dictId = url.host(percentEncoded: false),
              !dictId.isEmpty else {
            return nil
        }
        let rawPath = url.path(percentEncoded: false)
        let resourcePath = String(rawPath.drop(while: { $0 == "/" }))
        guard !resourcePath.isEmpty else { return nil }
        return (dictId, resourcePath)
    }

    /// Normalize a dictionary `index_language` string (DSL names or BCP-47) into a BCP-47 code.
    public static func normalizeLanguageCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let map: [String: String] = [
            "english": "en", "en": "en", "en-us": "en-US", "en_us": "en-US", "en-gb": "en-GB", "en_gb": "en-GB",
            "ukrainian": "uk", "uk": "uk", "uk-ua": "uk-UA",
            "german": "de", "deutsch": "de", "de": "de", "de-de": "de-DE",
            "french": "fr", "français": "fr", "fr": "fr", "fr-fr": "fr-FR",
            "spanish": "es", "español": "es", "es": "es", "es-es": "es-ES",
            "italian": "it", "italiano": "it", "it": "it", "it-it": "it-IT",
            "polish": "pl", "polski": "pl", "pl": "pl", "pl-pl": "pl-PL",
            "czech": "cs", "cs": "cs", "cs-cz": "cs-CZ",
            "portuguese": "pt", "pt": "pt", "pt-br": "pt-BR", "pt-pt": "pt-PT",
            "dutch": "nl", "nl": "nl", "nl-nl": "nl-NL",
            "japanese": "ja", "ja": "ja", "ja-jp": "ja-JP",
            "chinese": "zh", "zh": "zh", "zh-cn": "zh-CN", "zh-tw": "zh-TW",
            "korean": "ko", "ko": "ko", "ko-kr": "ko-KR",
            "arabic": "ar", "ar": "ar",
            "turkish": "tr", "tr": "tr",
            "greek": "el", "el": "el",
            "swedish": "sv", "sv": "sv",
            "norwegian": "nb", "nb": "nb",
            "finnish": "fi", "fi": "fi",
            "danish": "da", "da": "da",
            "hungarian": "hu", "hu": "hu",
            "romanian": "ro", "ro": "ro",
            "slovak": "sk", "sk": "sk",
            "croatian": "hr", "hr": "hr",
            "bulgarian": "bg", "bg": "bg",
            "hebrew": "he", "he": "he",
            "hindi": "hi", "hi": "hi",
            "russian": "ru", "ru": "ru",
        ]
        if let exact = map[lower] { return exact }

        if lower.hasPrefix("english") {
            if lower.contains("uk") || lower.contains("brit") { return "en-GB" }
            if lower.contains("us") || lower.contains("amer") { return "en-US" }
            return "en"
        }
        if lower.hasPrefix("german") { return "de" }
        if lower.hasPrefix("french") { return "fr" }
        if lower.hasPrefix("spanish") { return "es" }
        if lower.hasPrefix("ukrainian") { return "uk" }
        if lower.hasPrefix("chinese") { return "zh" }
        if lower.hasPrefix("portuguese") { return "pt" }

        // Accept standard BCP-47 like "en-AU", "fr-CA", "uk-UA"
        let parts = trimmed.split(separator: "-")
        if let first = parts.first, first.count == 2, first.allSatisfy(\.isLetter) {
            return trimmed
        }
        return nil
    }

    /// Resolve the best BCP-47 language code for speaking `word`:
    /// 1. User per-dictionary override
    /// 2. Dictionary `index_language` metadata
    /// 3. `NLLanguageRecognizer` fallback (with script heuristics + confidence >= 0.75)
    public static func resolveLanguageCode(
        word: String,
        dictIndexLanguage: String,
        preference: PronunciationVoicePreference
    ) -> String? {
        switch preference {
        case .disabled:
            return nil
        case .language(let code), .voice(_, let code):
            return normalizeLanguageCode(code) ?? code
        case .auto:
            break
        }

        if let metaLang = normalizeLanguageCode(dictIndexLanguage) {
            return metaLang
        }

        return detectLanguage(for: word)
    }

    /// Conservative language detection for short dictionary headwords.
    public static func detectLanguage(for word: String) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Fast script-specific cues for unambiguous Ukrainian / Japanese / Korean / Greek / Hebrew / Arabic
        let scalars = trimmed.unicodeScalars
        if scalars.contains(where: { "\u{0404}\u{0454}\u{0406}\u{0456}\u{0407}\u{0457}\u{0490}\u{0491}".unicodeScalars.contains($0) }) {
            return "uk"
        }
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) {
            return "ja"
        }
        if scalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) }) {
            return "ko"
        }
        if scalars.contains(where: { (0x0370...0x03FF).contains($0.value) }) {
            return "el"
        }
        if scalars.contains(where: { (0x0590...0x05FF).contains($0.value) }) {
            return "he"
        }
        if scalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            return "ar"
        }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        if let (lang, confidence) = hypotheses.max(by: { $0.value < $1.value }),
           lang != .undetermined,
           confidence >= 0.75 {
            return lang.rawValue
        }
        #endif

        // Pure ASCII words of length >= 2 default to English only when NLLanguageRecognizer
        // had no strong competing hypothesis (common for short English headwords).
        if trimmed.count >= 2 && scalars.allSatisfy({ $0.value < 128 }) && scalars.contains(where: { CharacterSet.letters.contains($0) }) {
            return "en"
        }

        return nil
    }

    public static func displayName(forLanguageCode code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }
}
