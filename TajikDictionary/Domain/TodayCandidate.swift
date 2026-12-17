import Foundation

/// Future bundle input: shared/dist/today_a2.v1.json alongside graded_readers.json.
/// Callers supply the trusted lesson mapping independently of the candidate bytes.
struct TodayCandidate {
    struct References {
        let lessonID: String
        let storyID: String
        let grammarItemID: String
    }

    struct Probe: Decodable {
        let delayDays: Int
        let prompt, conditions: String

        enum CodingKeys: String, CodingKey {
            case delayDays = "delay_days"
            case prompt, conditions
        }
    }

    struct Criterion: Decodable {
        let score: Int
        let criterion, example, feedback, next: String
        let alternative: String?
    }

    struct Recipe: Decodable {
        let guided, retry, `continue`, retrieve: String
    }

    private struct Document: Decodable {
        let schemaVersion: Int
        let status, mode: String
        let active, audioCredit: Bool
        let id, story, grammarItem: String
        let questions, forms: [String]
        let reader, write, supportTg, review: String
        let probe: Probe
        let rubric: [Criterion]
        let recipe: Recipe

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case audioCredit = "audio_credit"
            case grammarItem = "grammar_item"
            case supportTg = "support_tg"
            case status, mode, active, id, story, questions, forms, reader, write, review
            case probe, rubric, recipe
        }
    }

    let references: References
    let questions: [GradedStoryQuestion]
    let forms: [String]
    let reader, write, supportTg, review: String
    let probe: Probe
    let rubric: [Criterion]
    let recipe: Recipe

    enum ValidationError: Error {
        case unsupportedCandidate, invalidReferences, invalidContent
    }

    static func decode(_ data: Data, expected: References, stories: [GradedStory]) throws -> Self {
        let decoder = JSONDecoder()
        let doc = try decoder.decode(Document.self, from: data)
        guard doc.schemaVersion == 1, doc.status == "candidate", !doc.active,
              doc.mode == "text_only", !doc.audioCredit else {
            throw ValidationError.unsupportedCandidate
        }

        let matches = stories.filter { $0.id == doc.story }
        let ids = [doc.id, doc.story, doc.grammarItem] + doc.questions
        guard ids.allSatisfy({ !$0.isEmpty && !$0.contains(where: { $0.isWhitespace }) }),
              doc.id == expected.lessonID, doc.story == expected.storyID,
              doc.grammarItem == expected.grammarItemID,
              matches.count == 1, let story = matches.first, story.level == "A2",
              doc.questions.count == 3, Set(doc.questions).count == 3,
              doc.questions == story.questions.map(\.id),
              story.questions.allSatisfy({
                  $0.options.count >= 2 && $0.options.indices.contains($0.answerIndex)
              }) else {
            throw ValidationError.invalidReferences
        }

        let recipe = doc.recipe
        let text = [doc.reader, doc.write, doc.supportTg, doc.review,
                    doc.probe.prompt, doc.probe.conditions,
                    recipe.guided, recipe.retry, recipe.continue, recipe.retrieve]
        let expectedActions = ["guided", "retry", "continue"]
        let criteria = doc.rubric.flatMap { [$0.criterion, $0.example, $0.feedback, $0.next] }
            + doc.rubric.compactMap(\.alternative)
        guard doc.probe.delayDays == 7, doc.rubric.map(\.score) == [0, 1, 2],
              doc.rubric.last?.alternative != nil, doc.rubric.map(\.next) == expectedActions,
              doc.forms.count == 2, Set(doc.forms).count == 2,
              (text + criteria + doc.forms).allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else {
            throw ValidationError.invalidContent
        }

        return Self(references: expected, questions: story.questions, forms: doc.forms,
                    reader: doc.reader, write: doc.write, supportTg: doc.supportTg,
                    review: doc.review, probe: doc.probe, rubric: doc.rubric, recipe: recipe)
    }
}
