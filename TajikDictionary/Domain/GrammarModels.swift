import Foundation

enum class GrammarItemType: String, Codable, Hashable {
    case mcq
    case trueFalse = "true_false"
    case match
    case gapFill = "gap_fill"
    case transform
    case orderWords = "order_words"
    case errorCorrection = "error_correction"
    case freeWrite = "free_write"

    var isReceptive: Bool {
        self == .mcq || self == .trueFalse || self == .match
    }

    var isAutoGraded: Bool {
        self != .freeWrite
    }
}

struct GrammarLevelSummary: Identifiable, Hashable {
    let id: String
    let cefr: String
    let name: String
    let gseRange: (Int, Int)
    let description: String
    let exitCanDo: [String]

    static func == (lhs: GrammarLevelSummary, rhs: GrammarLevelSummary) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct GrammarTopicIndex: Identifiable, Hashable {
    let id: String
    let unitId: String
    let level: String
    let title: String
    let canDo: String
    let objectives: [String]
    let prerequisites: [String]
    let recycles: [String]
    let estimatedMinutes: Int
    let tags: [String]
}

struct GrammarUnitIndex: Identifiable, Hashable {
    let id: String
    let level: String
    let title: String
    let theme: String
    let prerequisites: [String]
    let estimatedMinutes: Int
    let topics: [GrammarTopicIndex]
}

struct GrammarCourseIndex {
    let schemaVersion: Int
    let title: String
    let levels: [GrammarLevelSummary]
    let units: [GrammarUnitIndex]
    let totalTopics: Int
    let totalItems: Int

    func unit(id: String) -> GrammarUnitIndex? {
        units.first { $0.id == id }
    }

    func topic(id: String) -> GrammarTopicIndex? {
        for u in units {
            if let t = u.topics.first(where: { $0.id == id }) {
                return t
            }
        }
        return nil
    }
}

struct GrammarMatchPair: Hashable {
    let left: String
    let right: String
}

struct GrammarItem: Identifiable, Hashable {
    let id: String
    let type: GrammarItemType
    let prompt: String
    var targets: String? = nil
    var feedback: String? = nil
    var options: [String] = []
    var answer: String? = nil
    var distractorFeedback: [String: String] = [:]
    var boolAnswer: Bool? = nil
    var pairs: [GrammarMatchPair] = []
    var blanks: [[String]] = []
    var answers: [String] = []
    var cue: String? = nil
    var tokens: [String] = []
    var error: String? = nil
    var minWords: Int = 0
    var modelAnswers: [String] = []
    var rubric: [String] = []
    var focus: [String] = []
}

struct GrammarExerciseSet: Identifiable {
    let id: String
    let topicId: String
    let stage: String
    let type: String
    let instruction: String
    let items: [GrammarItem]
}

struct GrammarTest: Identifiable {
    let id: String
    let scope: String
    let targetId: String
    let passMark: Double
    let instruction: String
    let items: [GrammarItem]
    var proseMd: String = ""
}

struct GrammarTopicDetail: Identifiable {
    let index: GrammarTopicIndex
    let sections: [String: String]
    let practice: [GrammarExerciseSet]
    let test: GrammarTest?

    var id: String { index.id }
}

struct GrammarUnitDetail: Identifiable {
    let index: GrammarUnitIndex
    let overviewMd: String
    let reviewMd: String
    let checklistMd: String
    let topics: [GrammarTopicDetail]
    let review: GrammarExerciseSet?
    let unitTest: GrammarTest?

    var id: String { index.id }

    func topic(id: String) -> GrammarTopicDetail? {
        topics.first { $0.index.id == id }
    }
}
