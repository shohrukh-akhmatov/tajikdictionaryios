import Foundation

struct LexicalSense: Identifiable, Sendable {
    let id: Int64
    let order: Int
    let pos: String?
    let register: String?
    let domain: String?
    let cefrLevel: String?
    let defEn: String?
    let grammarPattern: String?

    // lang -> gloss/usage
    let glosses: [String: SenseGloss]
    let examples: [SenseExample]
}

struct SenseGloss: Sendable {
    let gloss: String
    let usageNote: String?
}

struct SenseExample: Sendable {
    let tgText: String?
    let ruText: String?
    let enText: String?
    let uzText: String?
    let audioKey: String?
}

struct CollocationRecord: Sendable, Identifiable {
    let id: Int64
    let patternType: String
    let phrase: String
    let glossTg: String?
    let glossRu: String?
    let glossUz: String?
    let exampleEn: String?
}

struct PhrasalExpressionRecord: Sendable, Identifiable {
    let id: Int64
    let phrase: String
    let pos: String?
    let defEn: String?
    let glossTg: String?
    let glossRu: String?
    let glossUz: String?
    let exampleEn: String?
    let cefrLevel: String?
}

struct WordFamilyLink: Sendable, Identifiable {
    var id: String { "\(rootLemma)-\(headword)" }
    let rootLemma: String
    let entryId: Int64?
    let headword: String
    let pos: String
    let cefrLevel: String?
}

struct LexicalWarning: Sendable, Identifiable {
    let id: Int64
    let targetL1: String
    let warningType: String
    let title: String
    let explanation: String
}

struct LearnerDetail: Sendable {
    let entry: Entry
    let senses: [LexicalSense]
    let collocations: [CollocationRecord]
    let phrasalExpressions: [PhrasalExpressionRecord]
    let wordFamily: [WordFamilyLink]
    let warnings: [LexicalWarning]
}