import Foundation
import TheDictCore
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Represents a user tap or long-press on a dictionary section's speaker button inside `ArticleWebView`.
public struct PronunciationSpeakRequest: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let dictId: String
    public let headword: String
    public let languageHint: String
    public let audioUrl: String?
    public let slow: Bool

    public init(
        id: UUID = UUID(),
        dictId: String,
        headword: String,
        languageHint: String = "",
        audioUrl: String? = nil,
        slow: Bool = false
    ) {
        self.id = id
        self.dictId = dictId
        self.headword = headword
        self.languageHint = languageHint
        self.audioUrl = audioUrl
        self.slow = slow
    }
}

/// Manages embedded dictionary audio playback (`AVAudioPlayer`) and offline TTS (`AVSpeechSynthesizer`)
/// with 4-tier language/voice selection (user override > `index_language` > `NLLanguageRecognizer` > installed neural voices).
@MainActor
@Observable
public final class PronunciationAudioService: NSObject {
    public private(set) var speakingDictId: String?
    public private(set) var statusBanner: String?
    public private(set) var preferencesByDictId: [String: PronunciationVoicePreference] = [:]

    private let library: TheDictLibrary
    private let userDefaults: UserDefaults
    private var audioLoadTask: Task<Void, Never>?
    private static let preferencesKey = "thedict.pronunciationVoicePreferences"

    #if canImport(AVFoundation)
    private var audioPlayer: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    #endif

    public init(library: TheDictLibrary, userDefaults: UserDefaults = .standard) {
        self.library = library
        self.userDefaults = userDefaults
        super.init()
        loadPreferences()
        #if canImport(AVFoundation)
        synthesizer.delegate = self
        #endif
    }

    // MARK: - Per-Dictionary Preferences

    public func preference(for dictId: String) -> PronunciationVoicePreference {
        preferencesByDictId[dictId] ?? .auto
    }

    public func setPreference(_ pref: PronunciationVoicePreference, for dictId: String) {
        if case .auto = pref {
            preferencesByDictId.removeValue(forKey: dictId)
        } else {
            preferencesByDictId[dictId] = pref
        }
        savePreferences()
    }

    private func loadPreferences() {
        guard let data = userDefaults.data(forKey: Self.preferencesKey),
              let decoded = try? JSONDecoder().decode([String: PronunciationVoicePreference].self, from: data) else {
            return
        }
        preferencesByDictId = decoded
    }

    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferencesByDictId) {
            userDefaults.set(data, forKey: Self.preferencesKey)
        }
    }

    // MARK: - Stop / Lifecycle

    public func stop() {
        audioLoadTask?.cancel()
        audioLoadTask = nil
        #if canImport(AVFoundation)
        audioPlayer?.stop()
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        deactivateAudioSession()
        #endif
        speakingDictId = nil
    }

    // MARK: - Embedded Audio Playback (`thedict-res://` / `sound://`)

    public func playAudioResource(
        dictId: String,
        resourcePath: String,
        fallbackWord: String? = nil,
        fallbackLanguageHint: String = "",
        slow: Bool = false
    ) {
        stop()
        statusBanner = nil

        guard PronunciationLanguage.isNativeAudioFormat(path: resourcePath) else {
            if let word = fallbackWord, !word.isEmpty {
                speakWord(
                    dictId: dictId,
                    headword: word,
                    languageHint: fallbackLanguageHint,
                    slow: slow
                )
            } else {
                statusBanner = "This dictionary audio format isn't supported natively on Apple devices."
            }
            return
        }

        let library = self.library
        speakingDictId = dictId

        audioLoadTask = Task { @MainActor [weak self] in
            do {
                let resource = try await library.getResource(dictId: dictId, path: resourcePath)
                guard let self, !Task.isCancelled else { return }

                guard let resource, !resource.data.isEmpty else {
                    self.speakingDictId = nil
                    if let word = fallbackWord, !word.isEmpty {
                        self.speakWord(
                            dictId: dictId,
                            headword: word,
                            languageHint: fallbackLanguageHint,
                            slow: slow
                        )
                    } else {
                        self.statusBanner = "Audio clip not found in dictionary."
                    }
                    return
                }

                self.playAudioData(resource.data, dictId: dictId, slow: slow)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.speakingDictId = nil
                self.statusBanner = error.localizedDescription
            }
        }
    }

    // MARK: - Speaker Button Dispatch (Audio First, Offline TTS Fallback)

    public func handleSpeakRequest(_ request: PronunciationSpeakRequest) {
        // Toggle off if tapping the same active speaker normally
        if !request.slow && speakingDictId == request.dictId {
            stop()
            return
        }

        if let rawAudio = request.audioUrl,
           !rawAudio.isEmpty,
           let url = URL(string: rawAudio),
           let parsed = PronunciationLanguage.parseResourceURL(url) {
            playAudioResource(
                dictId: parsed.dictId,
                resourcePath: parsed.path,
                fallbackWord: request.headword,
                fallbackLanguageHint: request.languageHint,
                slow: request.slow
            )
            return
        }

        speakWord(
            dictId: request.dictId,
            headword: request.headword,
            languageHint: request.languageHint,
            slow: request.slow
        )
    }

    // MARK: - Offline TTS (`AVSpeechSynthesizer`)

    public func speakWord(
        dictId: String,
        headword: String,
        languageHint: String,
        slow: Bool = false
    ) {
        let trimmed = headword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stop()
        statusBanner = nil

        let pref = preference(for: dictId)
        if pref.isDisabled {
            statusBanner = "TTS is disabled for this dictionary."
            return
        }

        #if canImport(AVFoundation)
        guard let voice = bestVoice(for: trimmed, dictIndexLanguage: languageHint, preference: pref) else {
            let langCode = PronunciationLanguage.resolveLanguageCode(
                word: trimmed,
                dictIndexLanguage: languageHint,
                preference: pref
            )
            if let langCode {
                let name = PronunciationLanguage.displayName(forLanguageCode: langCode)
                statusBanner = "No offline voice installed for \(name). Download one in Settings → Accessibility → Spoken Content."
            } else {
                statusBanner = "Couldn't detect pronunciation language. Hold the speaker button to choose a language."
            }
            return
        }

        configureAudioSession()

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        utterance.rate = slow ? 0.34 : 0.48
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.05

        speakingDictId = dictId
        synthesizer.speak(utterance)
        #endif
    }

    // MARK: - Availability & Voice Selection (Premium > Enhanced > Default)

    /// Returns a map `dictId -> "audio" | "available" | "unavailable" | "disabled"` for the WebView bridge.
    public func ttsAvailabilityMap(
        for sections: [LookupSectionMeta],
        dictionaries: [DictionaryInfo]
    ) -> [String: String] {
        var result: [String: String] = [:]
        let dictMap = Dictionary(uniqueKeysWithValues: dictionaries.map { ($0.id, $0) })

        for sec in sections {
            let hasNativeAudio = sec.audioUrls.contains { raw in
                guard let url = URL(string: raw),
                      let parsed = PronunciationLanguage.parseResourceURL(url) else { return false }
                return PronunciationLanguage.isNativeAudioFormat(path: parsed.path)
            }
            if hasNativeAudio {
                result[sec.dictId] = "audio"
                continue
            }

            let pref = preference(for: sec.dictId)
            if pref.isDisabled {
                result[sec.dictId] = "disabled"
                continue
            }

            let indexLang = !sec.indexLanguage.isEmpty ? sec.indexLanguage : (dictMap[sec.dictId]?.indexLanguage ?? "")
            #if canImport(AVFoundation)
            if bestVoice(for: sec.headword, dictIndexLanguage: indexLang, preference: pref) != nil {
                result[sec.dictId] = "available"
            } else {
                result[sec.dictId] = "unavailable"
            }
            #else
            result[sec.dictId] = "unavailable"
            #endif
        }
        return result
    }

    /// Available language options installed on the device, grouped by BCP-47 code with quality indicator.
    public struct AvailableLanguageOption: Identifiable, Hashable, Sendable {
        public let code: String
        public let displayName: String
        public let hasEnhancedOrPremium: Bool

        public var id: String { code }
    }

    public func availableLanguages() -> [AvailableLanguageOption] {
        #if canImport(AVFoundation)
        let voices = AVSpeechSynthesisVoice.speechVoices()
        var bestByLang: [String: Bool] = [:]
        for v in voices {
            let isNeural = v.quality == .enhanced || v.quality == .premium
            if let existing = bestByLang[v.language] {
                bestByLang[v.language] = existing || isNeural
            } else {
                bestByLang[v.language] = isNeural
            }
        }
        return bestByLang.map { code, neural in
            AvailableLanguageOption(
                code: code,
                displayName: PronunciationLanguage.displayName(forLanguageCode: code),
                hasEnhancedOrPremium: neural
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        #else
        return []
        #endif
    }

    #if canImport(AVFoundation)
    private func bestVoice(
        for word: String,
        dictIndexLanguage: String,
        preference: PronunciationVoicePreference
    ) -> AVSpeechSynthesisVoice? {
        if let explicitId = preference.voiceIdentifier,
           let explicit = AVSpeechSynthesisVoice(identifier: explicitId) {
            return explicit
        }

        guard let langCode = PronunciationLanguage.resolveLanguageCode(
            word: word,
            dictIndexLanguage: dictIndexLanguage,
            preference: preference
        ) else {
            return nil
        }

        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        let exact = allVoices.filter { $0.language.caseInsensitiveCompare(langCode) == .orderedSame }
        let basePrefix = langCode.split(separator: "-").first.map(String.init)?.lowercased() ?? langCode.lowercased()
        let prefixMatches = allVoices.filter {
            $0.language.lowercased() == basePrefix || $0.language.lowercased().hasPrefix("\(basePrefix)-")
        }

        let candidates = !exact.isEmpty ? exact : prefixMatches
        if let best = candidates.max(by: { lhs, rhs in
            let lq = voiceQualityRank(lhs.quality)
            let rq = voiceQualityRank(rhs.quality)
            if lq != rq { return lq < rq }
            // Prefer en-US / en-GB over less common locales when base "en" is requested
            return voiceLocalePriority(lhs.language) < voiceLocalePriority(rhs.language)
        }) {
            return best
        }

        return AVSpeechSynthesisVoice(language: langCode)
    }

    private func voiceQualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 3
        case .enhanced: return 2
        case .default: return 1
        @unknown default: return 0
        }
    }

    private func voiceLocalePriority(_ language: String) -> Int {
        switch language.lowercased() {
        case "en-us": return 3
        case "en-gb": return 2
        default: return 1
        }
    }

    private func playAudioData(_ data: Data, dictId: String, slow: Bool) {
        configureAudioSession()
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            if slow {
                player.enableRate = true
                player.rate = 0.72
            }
            player.prepareToPlay()
            self.audioPlayer = player
            self.speakingDictId = dictId
            if !player.play() {
                self.speakingDictId = nil
                self.audioPlayer = nil
                self.statusBanner = "Unable to play dictionary audio."
            }
        } catch {
            self.speakingDictId = nil
            self.audioPlayer = nil
            self.statusBanner = "Unable to decode dictionary audio."
        }
    }

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }
    #endif
}

#if canImport(AVFoundation)
extension PronunciationAudioService: AVAudioPlayerDelegate {
    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.audioPlayer.map(ObjectIdentifier.init) == playerID {
                self.audioPlayer = nil
                self.speakingDictId = nil
                self.deactivateAudioSession()
            }
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let playerID = ObjectIdentifier(player)
        let message = error?.localizedDescription ?? "Audio playback failed."
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.audioPlayer.map(ObjectIdentifier.init) == playerID {
                self.audioPlayer = nil
                self.speakingDictId = nil
                self.statusBanner = message
                self.deactivateAudioSession()
            }
        }
    }
}

extension PronunciationAudioService: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.speakingDictId = nil
            self.deactivateAudioSession()
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.speakingDictId = nil
        }
    }
}
#endif
