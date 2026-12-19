import Foundation

struct MediaToken: Decodable, Hashable, Sendable {
    let word: String
    let entryId: Int64?

    enum CodingKeys: String, CodingKey {
        case word
        case entryId = "entry_id"
    }
}

struct MediaCue: Decodable, Identifiable, Hashable, Sendable {
    var id: String { "\(startMs)-\(text)" }
    let startMs: Int
    let endMs: Int
    let text: String
    let tokens: [MediaToken]

    enum CodingKeys: String, CodingKey {
        case startMs = "start_ms"
        case endMs = "end_ms"
        case text
        case tokens
    }
}

enum MediaQuestionAnswer: Decodable, Hashable, Sendable {
    case text(String)
    case bool(Bool)
    case choices([String])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let s = try? c.decode(String.self) {
            self = .text(s)
        } else if let arr = try? c.decode([String].self) {
            self = .choices(arr)
        } else {
            self = .text("")
        }
    }

    var displayValue: String {
        switch self {
        case .text(let s): return s
        case .bool(let b): return b ? "True" : "False"
        case .choices(let arr): return arr.first ?? ""
        }
    }

    func matches(_ candidate: String) -> Bool {
        let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch self {
        case .text(let s):
            return clean == s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        case .bool(let b):
            return clean == (b ? "true" : "false")
        case .choices(let arr):
            return arr.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == clean }
        }
    }
}

struct MediaQuestion: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let sequenceNo: Int
    let skillFocus: String
    let questionType: String
    let segmentStartMs: Int
    let segmentEndMs: Int
    let prompt: String
    let options: [String]?
    let answer: MediaQuestionAnswer
    let explanation: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sequenceNo = "sequence_no"
        case skillFocus = "skill_focus"
        case questionType = "question_type"
        case segmentStartMs = "segment_start_ms"
        case segmentEndMs = "segment_end_ms"
        case prompt
        case options
        case answer
        case blanks
        case explanation
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        sequenceNo = try values.decode(Int.self, forKey: .sequenceNo)
        skillFocus = try values.decode(String.self, forKey: .skillFocus)
        questionType = try values.decode(String.self, forKey: .questionType)
        segmentStartMs = try values.decode(Int.self, forKey: .segmentStartMs)
        segmentEndMs = try values.decode(Int.self, forKey: .segmentEndMs)
        prompt = try values.decode(String.self, forKey: .prompt)
        options = try values.decodeIfPresent([String].self, forKey: .options)
        explanation = try values.decodeIfPresent(String.self, forKey: .explanation)

        if questionType == "gap_fill", !values.contains(.answer) {
            // The current player accepts one typed answer. Never flatten several blanks.
            let blanks = try values.decode([[String]].self, forKey: .blanks)
            guard prompt.components(separatedBy: "___").count == 2,
                  blanks.count == 1, let accepted = blanks.first, !accepted.isEmpty,
                  accepted.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .blanks, in: values,
                    debugDescription: "Expected one gap with at least one nonempty accepted answer."
                )
            }
            answer = .choices(accepted)
        } else {
            answer = try values.decode(MediaQuestionAnswer.self, forKey: .answer)
        }
    }

    var effectiveOptions: [String] {
        if let options, !options.isEmpty {
            return options
        }
        if questionType == "true_false" {
            return ["True", "False"]
        }
        return []
    }
}

struct MediaLesson: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let seriesId: String
    let sequenceNo: Int
    let kind: String
    let title: String
    let objective: String
    let cefrLevel: String
    let durationSec: Int
    let hlsUrl: String?
    let audioOnlyUrl: String?
    let cues: [MediaCue]
    let questions: [MediaQuestion]

    enum CodingKeys: String, CodingKey {
        case id
        case seriesId = "series_id"
        case sequenceNo = "sequence_no"
        case kind
        case title
        case objective
        case cefrLevel = "cefr_level"
        case durationSec = "duration_sec"
        case hlsUrl = "hls_url"
        case audioOnlyUrl = "audio_only_url"
        case cues
        case questions
    }
}

struct MediaSeries: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let slug: String
    let title: String
    let description: String
    let targetLang: String
    let supportLang: String
    let cefrLevel: String
    let topic: String
    let sortOrder: Int

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case description
        case targetLang = "target_lang"
        case supportLang = "support_lang"
        case cefrLevel = "cefr_level"
        case topic
        case sortOrder = "sort_order"
    }
}

struct MediaCatalogSeed: Decodable, Sendable {
    let schemaVersion: Int
    let pilotVersion: String
    let series: [MediaSeries]
    let lessons: [MediaLesson]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case pilotVersion = "pilot_version"
        case series
        case lessons
    }
}

final class MediaCatalogRepository: @unchecked Sendable {
    static let shared = MediaCatalogRepository()

    private let catalogURL: URL?
    private let lock = NSLock()
    private var cachedCatalog: MediaCatalogSeed?

    init(bundleURL: URL? = Bundle.main.url(forResource: "media_catalog_seed", withExtension: "json")) {
        self.catalogURL = bundleURL
    }

    func loadCatalog() -> MediaCatalogSeed? {
        lock.lock()
        if let cached = cachedCatalog {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let catalogURL,
              let data = try? Data(contentsOf: catalogURL),
              let decoded = try? JSONDecoder().decode(MediaCatalogSeed.self, from: data) else {
            return nil
        }

        lock.lock()
        cachedCatalog = decoded
        lock.unlock()
        return decoded
    }

    func sortedSeries() -> [MediaSeries] {
        (loadCatalog()?.series ?? []).sorted { $0.sortOrder < $1.sortOrder }
    }

    func lessons(inSeries seriesId: String) -> [MediaLesson] {
        (loadCatalog()?.lessons ?? [])
            .filter { $0.seriesId == seriesId }
            .sorted { $0.sequenceNo < $1.sequenceNo }
    }

    func lesson(id lessonId: String) -> MediaLesson? {
        loadCatalog()?.lessons.first { $0.id == lessonId }
    }
}
