import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// A single decoded immutable JSON root. Concurrent misses share one decode;
/// memory warnings invalidate its generation without waiting for file I/O.
final class GrammarDecodedRootCache: @unchecked Sendable {
    private final class Box: NSObject {
        let root: [String: Any]
        init(_ root: [String: Any]) { self.root = root }
    }

    private let loadLock = NSLock()
    private let stateLock = NSLock()
    private let cache = NSCache<NSString, Box>()
    private let key = "course-root" as NSString
    private var generation = UUID()

    init() { cache.countLimit = 1 }

    /// The read is synchronous, never retained, and only decodes immutable
    /// JSONSerialization values. An evicted in-flight result serves its
    /// existing caller but cannot repopulate the cache after a memory warning.
    func load(read: () throws -> Data) throws -> [String: Any] {
        loadLock.lock()
        defer { loadLock.unlock() }

        stateLock.lock()
        if let cached = cache.object(forKey: key) {
            stateLock.unlock()
            return cached.root
        }
        let startedGeneration = generation
        stateLock.unlock()

        let data = try read()
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "GrammarRepository", code: 422,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid grammar_course.json root"])
        }

        stateLock.lock()
        if generation == startedGeneration {
            cache.setObject(Box(root), forKey: key, cost: data.count)
        }
        stateLock.unlock()
        return root
    }

    func evict() {
        // Do not acquire loadLock from a UIKit memory-warning callback.
        stateLock.lock()
        generation = UUID()
        let retained = cache.object(forKey: key)
        cache.removeObject(forKey: key)
        stateLock.unlock()
        // Release the potentially large decoded graph outside the state lock.
        withExtendedLifetime(retained) {}
    }
}

private final class GrammarUnitBox: NSObject {
    let unit: GrammarUnitDetail
    init(_ unit: GrammarUnitDetail) { self.unit = unit }
}

private final class GrammarTestBox: NSObject {
    let test: GrammarTest
    init(_ test: GrammarTest) { self.test = test }
}

/// Lazy repository for `shared/dist/grammar_course.json` with per-unit `NSCache`.
final class GrammarRepository {
    private let courseURL: URL?
    private let lock = NSLock()
    private var cachedIndex: GrammarCourseIndex?
    private let rootCache = GrammarDecodedRootCache()
    private let unitCache = NSCache<NSString, GrammarUnitBox>()
    private let levelTestCache = NSCache<NSString, GrammarTestBox>()
    private let memoryWarningCenter: NotificationCenter
    private var memoryWarningObserver: NSObjectProtocol?

    init(courseURL: URL? = Bundle.main.url(forResource: "grammar_course", withExtension: "json"),
         memoryWarningCenter: NotificationCenter = .default) {
        self.courseURL = courseURL
        self.memoryWarningCenter = memoryWarningCenter
        self.unitCache.countLimit = 8
        #if canImport(UIKit)
        let cache = rootCache
        memoryWarningObserver = memoryWarningCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak cache] _ in
            cache?.evict()
        }
        #endif
    }

    deinit {
        if let observer = memoryWarningObserver {
            memoryWarningCenter.removeObserver(observer)
        }
    }

    func loadIndex() throws -> GrammarCourseIndex {
        lock.lock()
        if let idx = cachedIndex {
            lock.unlock()
            return idx
        }
        lock.unlock()

        let root = try loadRootDictionary()
        let schemaVersion = (root["schema_version"] as? NSNumber)?.intValue ?? 1
        let course = root["course"] as? [String: Any] ?? [:]
        let title = course["title"] as? String ?? "English Grammar Course"
        let rawLevels = root["levels"] as? [[String: Any]] ?? []
        let levels = rawLevels.map(Self.parseLevelSummary)
        let rawUnits = root["units"] as? [[String: Any]] ?? []
        let units = rawUnits.map(Self.parseUnitIndex)
        let stats = root["stats"] as? [String: Any] ?? [:]
        let totalTopics = (stats["topics"] as? NSNumber)?.intValue ?? units.reduce(0) { $0 + $1.topics.count }
        let totalItems = (stats["items"] as? NSNumber)?.intValue ?? 0

        let index = GrammarCourseIndex(
            schemaVersion: schemaVersion,
            title: title,
            levels: levels,
            units: units,
            totalTopics: totalTopics,
            totalItems: totalItems
        )

        lock.lock()
        cachedIndex = index
        lock.unlock()
        return index
    }

    func loadUnit(id unitId: String) throws -> GrammarUnitDetail? {
        let key = unitId as NSString
        if let box = unitCache.object(forKey: key) {
            return box.unit
        }
        let root = try loadRootDictionary()
        let rawUnits = root["units"] as? [[String: Any]] ?? []
        guard let rawUnit = rawUnits.first(where: { ($0["id"] as? String) == unitId }) else {
            return nil
        }
        let detail = Self.parseUnitDetail(rawUnit)
        unitCache.setObject(GrammarUnitBox(detail), forKey: key)
        return detail
    }

    func loadTopic(id topicId: String) throws -> GrammarTopicDetail? {
        let idx = try loadIndex()
        guard let topicIdx = idx.topic(id: topicId) else { return nil }
        return try loadUnit(id: topicIdx.unitId)?.topic(id: topicId)
    }

    func loadLevelTest(level levelId: String) throws -> GrammarTest? {
        let key = levelId as NSString
        if let box = levelTestCache.object(forKey: key) {
            return box.test
        }
        let root = try loadRootDictionary()
        let rawTests = root["level_tests"] as? [String: [String: Any]] ?? [:]
        guard let rawTest = rawTests[levelId] else { return nil }
        let test = Self.parseTest(rawTest, fallbackTarget: levelId)
        levelTestCache.setObject(GrammarTestBox(test), forKey: key)
        return test
    }

    private func loadRootDictionary() throws -> [String: Any] {
        guard let url = courseURL else {
            throw NSError(domain: "GrammarRepository", code: 404, userInfo: [NSLocalizedDescriptionKey: "grammar_course.json not found"])
        }
        return try rootCache.load { try Data(contentsOf: url, options: .mappedIfSafe) }
    }

    private static func parseLevelSummary(_ dict: [String: Any]) -> GrammarLevelSummary {
        let gse = (dict["gse_range"] as? [NSNumber])?.map(\.intValue) ?? [10, 90]
        return GrammarLevelSummary(
            id: dict["id"] as? String ?? "",
            cefr: dict["cefr"] as? String ?? "",
            name: dict["name"] as? String ?? "",
            gseRange: (gse.first ?? 10, gse.last ?? 90),
            description: dict["description"] as? String ?? "",
            exitCanDo: dict["exit_can_do"] as? [String] ?? []
        )
    }

    private static func parseTopicIndex(_ dict: [String: Any]) -> GrammarTopicIndex {
        GrammarTopicIndex(
            id: dict["id"] as? String ?? "",
            unitId: dict["unit"] as? String ?? "",
            level: dict["level"] as? String ?? "",
            title: dict["title"] as? String ?? "",
            canDo: dict["can_do"] as? String ?? "",
            objectives: parseObjectives(dict["objectives"]),
            prerequisites: dict["prerequisites"] as? [String] ?? [],
            recycles: dict["recycles"] as? [String] ?? [],
            estimatedMinutes: (dict["estimated_minutes"] as? NSNumber)?.intValue ?? 0,
            tags: dict["tags"] as? [String] ?? []
        )
    }

    private static func parseObjectives(_ raw: Any?) -> [String] {
        if let arr = raw as? [String] {
            return arr
        }
        guard let map = raw as? [String: Any] else { return [] }
        let ordered = [("meaning", "Meaning"), ("form", "Form"), ("use", "Use")]
        var out: [String] = []
        for (k, label) in ordered {
            if let text = (map[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                out.append("\(label): \(text)")
            }
        }
        for (k, v) in map where k != "meaning" && k != "form" && k != "use" {
            if let text = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                out.append("\(k.capitalized): \(text)")
            }
        }
        return out
    }

    private static func parseUnitIndex(_ dict: [String: Any]) -> GrammarUnitIndex {
        let rawTopics = dict["topics"] as? [[String: Any]] ?? []
        return GrammarUnitIndex(
            id: dict["id"] as? String ?? "",
            level: dict["level"] as? String ?? "",
            title: dict["title"] as? String ?? "",
            theme: dict["theme"] as? String ?? "",
            prerequisites: dict["prerequisites"] as? [String] ?? [],
            estimatedMinutes: (dict["estimated_minutes"] as? NSNumber)?.intValue ?? 0,
            topics: rawTopics.map(parseTopicIndex)
        )
    }

    private static func parseUnitDetail(_ dict: [String: Any]) -> GrammarUnitDetail {
        let rawTopics = dict["topics"] as? [[String: Any]] ?? []
        let topics = rawTopics.map(parseTopicDetail)
        let index = GrammarUnitIndex(
            id: dict["id"] as? String ?? "",
            level: dict["level"] as? String ?? "",
            title: dict["title"] as? String ?? "",
            theme: dict["theme"] as? String ?? "",
            prerequisites: dict["prerequisites"] as? [String] ?? [],
            estimatedMinutes: (dict["estimated_minutes"] as? NSNumber)?.intValue ?? 0,
            topics: topics.map(\.index)
        )
        let review = (dict["review"] as? [String: Any]).map(parseExerciseSet)
        let unitTest = (dict["unit_test"] as? [String: Any]).map { parseTest($0, fallbackTarget: index.id) }
        return GrammarUnitDetail(
            index: index,
            overviewMd: dict["overview_md"] as? String ?? "",
            reviewMd: dict["review_md"] as? String ?? "",
            checklistMd: dict["checklist_md"] as? String ?? "",
            topics: topics,
            review: review,
            unitTest: unitTest
        )
    }

    private static func parseTopicDetail(_ dict: [String: Any]) -> GrammarTopicDetail {
        let index = parseTopicIndex(dict)
        let sections = dict["sections"] as? [String: String] ?? [:]
        let rawPractice = dict["practice"] as? [[String: Any]] ?? []
        let practice = rawPractice.map(parseExerciseSet)
        let test = (dict["test"] as? [String: Any]).map { parseTest($0, fallbackTarget: index.id) }
        return GrammarTopicDetail(index: index, sections: sections, practice: practice, test: test)
    }

    private static func parseExerciseSet(_ dict: [String: Any]) -> GrammarExerciseSet {
        let parentType = dict["type"] as? String
        let rawItems = dict["items"] as? [[String: Any]] ?? []
        return GrammarExerciseSet(
            id: dict["id"] as? String ?? "",
            topicId: dict["topic"] as? String ?? "",
            stage: dict["stage"] as? String ?? "",
            type: parentType ?? "",
            instruction: dict["instruction"] as? String ?? "",
            items: rawItems.map { parseItem($0, parentType: parentType) }
        )
    }

    private static func parseTest(_ dict: [String: Any], fallbackTarget: String) -> GrammarTest {
        let targetId = (dict["topic"] as? String)
            ?? (dict["unit"] as? String)
            ?? (dict["level"] as? String)
            ?? fallbackTarget
        let rawItems = dict["items"] as? [[String: Any]] ?? []
        return GrammarTest(
            id: dict["id"] as? String ?? "",
            scope: dict["scope"] as? String ?? "",
            targetId: targetId,
            passMark: (dict["pass_mark"] as? NSNumber)?.doubleValue ?? 0.75,
            instruction: dict["instruction"] as? String ?? "",
            items: rawItems.map { parseItem($0, parentType: nil) },
            proseMd: dict["prose_md"] as? String ?? ""
        )
    }

    private static func parseItem(_ dict: [String: Any], parentType: String?) -> GrammarItem {
        let wire = (dict["type"] as? String) ?? parentType ?? "mcq"
        let itemType = GrammarItemType(rawValue: wire) ?? .mcq
        let rawPairs = dict["pairs"] as? [[String]] ?? []
        let pairs = rawPairs.compactMap { pair -> GrammarMatchPair? in
            guard pair.count >= 2 else { return nil }
            return GrammarMatchPair(left: pair[0], right: pair[1])
        }
        let blanks = dict["blanks"] as? [[String]] ?? []
        let distractorFeedback = dict["distractor_feedback"] as? [String: String] ?? [:]

        var mcqAnswer: String? = nil
        var boolAnswer: Bool? = nil
        var listAnswers: [String] = []
        if itemType == .mcq {
            mcqAnswer = dict["answer"] as? String
        } else if itemType == .trueFalse {
            boolAnswer = dict["answer"] as? Bool
        } else if itemType == .transform || itemType == .orderWords || itemType == .errorCorrection {
            listAnswers = dict["answer"] as? [String] ?? []
        }

        return GrammarItem(
            id: dict["id"] as? String ?? "",
            type: itemType,
            prompt: dict["prompt"] as? String ?? "",
            targets: dict["targets"] as? String,
            feedback: dict["feedback"] as? String,
            options: dict["options"] as? [String] ?? [],
            answer: mcqAnswer,
            distractorFeedback: distractorFeedback,
            boolAnswer: boolAnswer,
            pairs: pairs,
            blanks: blanks,
            answers: listAnswers,
            cue: dict["cue"] as? String,
            tokens: dict["tokens"] as? [String] ?? [],
            error: dict["error"] as? String,
            minWords: (dict["min_words"] as? NSNumber)?.intValue ?? 0,
            modelAnswers: dict["model_answers"] as? [String] ?? [],
            rubric: dict["rubric"] as? [String] ?? [],
            focus: dict["focus"] as? [String] ?? []
        )
    }
}
