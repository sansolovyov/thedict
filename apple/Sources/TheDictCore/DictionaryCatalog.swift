import Foundation

public enum CatalogSource: String, Codable, Hashable, Sendable {
    case featured
    case freeDict
    case customURL
}

public enum CatalogDownloadFormat: String, Codable, Hashable, Sendable {
    case zip
    case slob
    case mdx
    case ifo
    case dsl
    case thedict
    case unknown

    public var label: String {
        switch self {
        case .zip: return "ZIP"
        case .slob: return "Slob"
        case .mdx: return "MDict"
        case .ifo: return "StarDict"
        case .dsl: return "Lingvo DSL"
        case .thedict: return "TheDict"
        case .unknown: return "Dictionary"
        }
    }

    public static func detect(from url: URL) -> CatalogDownloadFormat {
        let nameLower = url.lastPathComponent.lowercased()
        if nameLower.hasSuffix(".dsl.dz") || nameLower.hasSuffix(".dsl") {
            return .dsl
        }
        switch url.pathExtension.lowercased() {
        case "zip": return .zip
        case "slob": return .slob
        case "mdx": return .mdx
        case "ifo": return .ifo
        case "thedict", "db", "sqlite": return .thedict
        default: return .unknown
        }
    }
}

public struct CatalogDictionary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let downloadURL: URL
    public let format: CatalogDownloadFormat
    public let sizeBytes: Int64?
    public let entryCount: Int?
    public let languageDescription: String
    public let license: String?
    public let status: String?
    public let source: CatalogSource
    public let isStarter: Bool
    public let matchKeywords: [String]

    public init(
        id: String,
        title: String,
        subtitle: String,
        downloadURL: URL,
        format: CatalogDownloadFormat,
        sizeBytes: Int64? = nil,
        entryCount: Int? = nil,
        languageDescription: String = "",
        license: String? = nil,
        status: String? = nil,
        source: CatalogSource = .featured,
        isStarter: Bool = false,
        matchKeywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.downloadURL = downloadURL
        self.format = format
        self.sizeBytes = sizeBytes
        self.entryCount = entryCount
        self.languageDescription = languageDescription
        self.license = license
        self.status = status
        self.source = source
        self.isStarter = isStarter
        self.matchKeywords = matchKeywords
    }

    public var isStable: Bool {
        status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stable"
    }

    public var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        return Self.formatByteCount(sizeBytes)
    }

    public var formattedEntryCount: String? {
        guard let entryCount, entryCount > 0 else { return nil }
        return Self.formatEntryCount(entryCount)
    }

    public func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let terms = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let haystack = (
            [title, subtitle, languageDescription, id] + matchKeywords
        ).joined(separator: " ").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    public static func formatEntryCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM entries", Double(count) / 1_000_000.0)
        } else if count >= 10_000 {
            return "\(count / 1_000)k entries"
        } else if count >= 1_000 {
            return String(format: "%.1fk entries", Double(count) / 1_000.0)
        } else {
            return "\(count) entries"
        }
    }
}

public enum DictionaryCatalog {
    public static let webster1913 = CatalogDictionary(
        id: "webster1913-sansolovyov",
        title: "Webster's 1913 Unabridged",
        subtitle: "113,983 entries · Classic English dictionary with authentic pronunciations & etymologies (sansolovyov/websters1913)",
        downloadURL: URL(string: "https://github.com/sansolovyov/websters1913/releases/download/v1.0/webster1913-mdict.zip")!,
        format: .zip,
        sizeBytes: 17_528_715,
        entryCount: 113_983,
        languageDescription: "English",
        license: "Public Domain",
        status: "stable",
        source: .featured,
        isStarter: true,
        matchKeywords: ["webster", "1913", "english", "unabridged", "mdict", "sansolovyov"]
    )

    /// Always-available offline curated dictionaries.
    public static let featured: [CatalogDictionary] = [webster1913]

    public static let freeDictDatabaseURL = URL(string: "https://freedict.org/freedict-database.json")!
    public static let defaultMinimumHeadwords = 5_000

    // MARK: - FreeDict Parsing

    private struct RawFreeDictEntry: Decodable {
        let name: String?
        let description: String?
        let headwords: FlexibleInt?
        let edition: String?
        let status: String?
        let releases: [RawFreeDictRelease]?
    }

    private struct RawFreeDictRelease: Decodable {
        let urlString: String?
        let platform: String?
        let size: FlexibleInt64?
        let version: String?

        enum CodingKeys: String, CodingKey {
            case urlString = "URL"
            case platform
            case size
            case version
        }
    }

    private struct FlexibleInt: Decodable {
        let value: Int

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let intVal = try? container.decode(Int.self) {
                value = intVal
            } else if let strVal = try? container.decode(String.self),
                      let parsed = Int(strVal.trimmingCharacters(in: .whitespacesAndNewlines)) {
                value = parsed
            } else {
                value = 0
            }
        }
    }

    private struct FlexibleInt64: Decodable {
        let value: Int64

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let intVal = try? container.decode(Int64.self) {
                value = intVal
            } else if let strVal = try? container.decode(String.self),
                      let parsed = Int64(strVal.trimmingCharacters(in: .whitespacesAndNewlines)) {
                value = parsed
            } else {
                value = 0
            }
        }
    }

    /// Parses `https://freedict.org/freedict-database.json` into sorted `CatalogDictionary` entries
    /// backed by single-file `.slob` releases.
    public static func parseFreeDictDatabase(_ data: Data) throws -> [CatalogDictionary] {
        let rawEntries = try JSONDecoder().decode([RawFreeDictEntry].self, from: data)
        var results: [CatalogDictionary] = []
        results.reserveCapacity(rawEntries.count)

        for entry in rawEntries {
            guard let pairCode = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pairCode.isEmpty,
                  let releases = entry.releases,
                  let slobRelease = releases.first(where: { $0.platform?.lowercased() == "slob" }),
                  let urlStr = slobRelease.urlString,
                  let downloadURL = URL(string: urlStr) else {
                continue
            }

            let headwords = entry.headwords?.value ?? 0
            let sizeBytes = slobRelease.size?.value
            let pairTitle = formatLanguagePair(pairCode)
            let edition = entry.edition ?? slobRelease.version ?? ""
            let subtitleParts: [String] = [
                headwords > 0 ? CatalogDictionary.formatEntryCount(headwords) : nil,
                edition.isEmpty ? nil : "FreeDict \(edition)",
            ].compactMap { $0 }

            let keywords = [
                pairCode,
                "freedict",
                "slob",
                entry.description ?? "",
            ].filter { !$0.isEmpty }

            results.append(
                CatalogDictionary(
                    id: "freedict-\(pairCode)",
                    title: pairTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    downloadURL: downloadURL,
                    format: .slob,
                    sizeBytes: (sizeBytes ?? 0) > 0 ? sizeBytes : nil,
                    entryCount: headwords > 0 ? headwords : nil,
                    languageDescription: pairTitle,
                    license: "Open Source (FreeDict)",
                    status: entry.status,
                    source: .freeDict,
                    isStarter: false,
                    matchKeywords: keywords
                )
            )
        }

        return results.sorted { lhs, rhs in
            let lCount = lhs.entryCount ?? 0
            let rCount = rhs.entryCount ?? 0
            if lCount != rCount {
                return lCount > rCount
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    public static func formatLanguagePair(_ code: String) -> String {
        let parts = code.split(separator: "-").map(String.init)
        guard parts.count == 2 else { return code }
        let src = localizedLanguageName(forISO639_3: parts[0])
        let dst = localizedLanguageName(forISO639_3: parts[1])
        return "\(src) → \(dst)"
    }

    public static func localizedLanguageName(forISO639_3 code: String) -> String {
        let lower = code.lowercased()
        if let mapped = iso639_3Fallback[lower] {
            if let localized = Locale.current.localizedString(forLanguageCode: mapped.iso639_1),
               !localized.isEmpty {
                return localized.prefix(1).uppercased() + localized.dropFirst()
            }
            return mapped.englishName
        }
        if let localized = Locale.current.localizedString(forLanguageCode: lower),
           !localized.isEmpty,
           localized.lowercased() != lower {
            return localized.prefix(1).uppercased() + localized.dropFirst()
        }
        return code.uppercased()
    }

    private struct LanguageFallback {
        let iso639_1: String
        let englishName: String
    }

    private static let iso639_3Fallback: [String: LanguageFallback] = [
        "afr": LanguageFallback(iso639_1: "af", englishName: "Afrikaans"),
        "ara": LanguageFallback(iso639_1: "ar", englishName: "Arabic"),
        "ast": LanguageFallback(iso639_1: "ast", englishName: "Asturian"),
        "bel": LanguageFallback(iso639_1: "be", englishName: "Belarusian"),
        "ben": LanguageFallback(iso639_1: "bn", englishName: "Bengali"),
        "bos": LanguageFallback(iso639_1: "bs", englishName: "Bosnian"),
        "bre": LanguageFallback(iso639_1: "br", englishName: "Breton"),
        "bul": LanguageFallback(iso639_1: "bg", englishName: "Bulgarian"),
        "cat": LanguageFallback(iso639_1: "ca", englishName: "Catalan"),
        "ces": LanguageFallback(iso639_1: "cs", englishName: "Czech"),
        "ckb": LanguageFallback(iso639_1: "ckb", englishName: "Central Kurdish"),
        "cmn": LanguageFallback(iso639_1: "zh", englishName: "Chinese"),
        "cym": LanguageFallback(iso639_1: "cy", englishName: "Welsh"),
        "dan": LanguageFallback(iso639_1: "da", englishName: "Danish"),
        "deu": LanguageFallback(iso639_1: "de", englishName: "German"),
        "ell": LanguageFallback(iso639_1: "el", englishName: "Greek"),
        "eng": LanguageFallback(iso639_1: "en", englishName: "English"),
        "epo": LanguageFallback(iso639_1: "eo", englishName: "Esperanto"),
        "est": LanguageFallback(iso639_1: "et", englishName: "Estonian"),
        "eus": LanguageFallback(iso639_1: "eu", englishName: "Basque"),
        "fas": LanguageFallback(iso639_1: "fa", englishName: "Persian"),
        "fin": LanguageFallback(iso639_1: "fi", englishName: "Finnish"),
        "fra": LanguageFallback(iso639_1: "fr", englishName: "French"),
        "gla": LanguageFallback(iso639_1: "gd", englishName: "Scottish Gaelic"),
        "gle": LanguageFallback(iso639_1: "ga", englishName: "Irish"),
        "glg": LanguageFallback(iso639_1: "gl", englishName: "Galician"),
        "heb": LanguageFallback(iso639_1: "he", englishName: "Hebrew"),
        "hin": LanguageFallback(iso639_1: "hi", englishName: "Hindi"),
        "hrv": LanguageFallback(iso639_1: "hr", englishName: "Croatian"),
        "hun": LanguageFallback(iso639_1: "hu", englishName: "Hungarian"),
        "hye": LanguageFallback(iso639_1: "hy", englishName: "Armenian"),
        "ind": LanguageFallback(iso639_1: "id", englishName: "Indonesian"),
        "isl": LanguageFallback(iso639_1: "is", englishName: "Icelandic"),
        "ita": LanguageFallback(iso639_1: "it", englishName: "Italian"),
        "jpn": LanguageFallback(iso639_1: "ja", englishName: "Japanese"),
        "kat": LanguageFallback(iso639_1: "ka", englishName: "Georgian"),
        "kaz": LanguageFallback(iso639_1: "kk", englishName: "Kazakh"),
        "khm": LanguageFallback(iso639_1: "km", englishName: "Khmer"),
        "kor": LanguageFallback(iso639_1: "ko", englishName: "Korean"),
        "kur": LanguageFallback(iso639_1: "ku", englishName: "Kurdish"),
        "lat": LanguageFallback(iso639_1: "la", englishName: "Latin"),
        "lav": LanguageFallback(iso639_1: "lv", englishName: "Latvian"),
        "lit": LanguageFallback(iso639_1: "lt", englishName: "Lithuanian"),
        "mkd": LanguageFallback(iso639_1: "mk", englishName: "Macedonian"),
        "msa": LanguageFallback(iso639_1: "ms", englishName: "Malay"),
        "nld": LanguageFallback(iso639_1: "nl", englishName: "Dutch"),
        "nno": LanguageFallback(iso639_1: "nn", englishName: "Norwegian Nynorsk"),
        "nob": LanguageFallback(iso639_1: "nb", englishName: "Norwegian Bokmål"),
        "nor": LanguageFallback(iso639_1: "no", englishName: "Norwegian"),
        "oci": LanguageFallback(iso639_1: "oc", englishName: "Occitan"),
        "pol": LanguageFallback(iso639_1: "pl", englishName: "Polish"),
        "por": LanguageFallback(iso639_1: "pt", englishName: "Portuguese"),
        "ron": LanguageFallback(iso639_1: "ro", englishName: "Romanian"),
        "rus": LanguageFallback(iso639_1: "ru", englishName: "Russian"),
        "san": LanguageFallback(iso639_1: "sa", englishName: "Sanskrit"),
        "slk": LanguageFallback(iso639_1: "sk", englishName: "Slovak"),
        "slv": LanguageFallback(iso639_1: "sl", englishName: "Slovenian"),
        "spa": LanguageFallback(iso639_1: "es", englishName: "Spanish"),
        "sqi": LanguageFallback(iso639_1: "sq", englishName: "Albanian"),
        "srp": LanguageFallback(iso639_1: "sr", englishName: "Serbian"),
        "swa": LanguageFallback(iso639_1: "sw", englishName: "Swahili"),
        "swe": LanguageFallback(iso639_1: "sv", englishName: "Swedish"),
        "tam": LanguageFallback(iso639_1: "ta", englishName: "Tamil"),
        "tel": LanguageFallback(iso639_1: "te", englishName: "Telugu"),
        "tgl": LanguageFallback(iso639_1: "tl", englishName: "Tagalog"),
        "tha": LanguageFallback(iso639_1: "th", englishName: "Thai"),
        "tur": LanguageFallback(iso639_1: "tr", englishName: "Turkish"),
        "ukr": LanguageFallback(iso639_1: "uk", englishName: "Ukrainian"),
        "urd": LanguageFallback(iso639_1: "ur", englishName: "Urdu"),
        "vie": LanguageFallback(iso639_1: "vi", englishName: "Vietnamese"),
        "wol": LanguageFallback(iso639_1: "wo", englishName: "Wolof"),
        "zho": LanguageFallback(iso639_1: "zh", englishName: "Chinese"),
    ]
}

/// Fetches and caches the live FreeDict bilingual `.slob` catalog.
public actor FreeDictCatalogService {
    public static let shared = FreeDictCatalogService()

    private var memoryCache: [CatalogDictionary]?
    private var memoryCacheDate: Date?
    private let cacheTTL: TimeInterval = 24 * 60 * 60

    private var diskCacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("thedict-freedict-catalog.json")
    }

    public init() {}

    /// Returns any previously cached FreeDict items without hitting the network.
    public func cachedItems() -> [CatalogDictionary] {
        if let memoryCache {
            return memoryCache
        }
        if let disk = loadDiskCache() {
            memoryCache = disk.items
            memoryCacheDate = disk.date
            return disk.items
        }
        return []
    }

    /// Loads FreeDict dictionaries from cache or live network, falling back to stale cache if offline.
    public func loadCatalog(forceRefresh: Bool = false) async throws -> [CatalogDictionary] {
        if !forceRefresh {
            if let memoryCache, let date = memoryCacheDate,
               Date().timeIntervalSince(date) < cacheTTL {
                return memoryCache
            }
            if let disk = loadDiskCache(),
               Date().timeIntervalSince(disk.date) < cacheTTL {
                memoryCache = disk.items
                memoryCacheDate = disk.date
                return disk.items
            }
        }

        do {
            var request = URLRequest(url: DictionaryCatalog.freeDictDatabaseURL)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw TheDictError("FreeDict catalog returned HTTP \(http.statusCode).")
            }
            let parsed = try DictionaryCatalog.parseFreeDictDatabase(data)
            memoryCache = parsed
            memoryCacheDate = Date()
            saveDiskCache(data)
            return parsed
        } catch {
            if let memoryCache, !memoryCache.isEmpty {
                return memoryCache
            }
            if let disk = loadDiskCache(), !disk.items.isEmpty {
                memoryCache = disk.items
                memoryCacheDate = disk.date
                return disk.items
            }
            throw error
        }
    }

    private func loadDiskCache() -> (items: [CatalogDictionary], date: Date)? {
        let url = diskCacheURL
        guard let data = try? Data(contentsOf: url),
              let items = try? DictionaryCatalog.parseFreeDictDatabase(data) else {
            return nil
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modDate = (attrs?[.modificationDate] as? Date) ?? .distantPast
        return (items, modDate)
    }

    private func saveDiskCache(_ data: Data) {
        try? data.write(to: diskCacheURL, options: .atomic)
    }
}
