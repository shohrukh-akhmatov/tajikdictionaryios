import Foundation
import SwiftData

struct GradedPhraseSelection: Equatable {
    let storyID: String
    let prose: [UInt8]
    let start: Int
    let end: Int
    let phrase: String
    let contextSentence: String

    private static func tokenRanges(in prose: String) -> [NSRange] {
        let text = prose as NSString
        guard let regex = try? NSRegularExpression(pattern: "\\S+") else { return [] }
        return regex.matches(in: prose, range: NSRange(location: 0, length: text.length)).map(\.range)
    }

    static func tokenMatches(prose: String, index: Int, raw: String) -> Bool {
        let ranges = tokenRanges(in: prose)
        guard ranges.indices.contains(index) else { return false }
        return (prose as NSString).substring(with: ranges[index]).utf8.elementsEqual(raw.utf8)
    }

    static func capture(storyID: String, prose: String, start: Int?, end: Int?) -> Self? {
        guard !storyID.isEmpty, let start, let end else { return nil }
        let lo = min(start, end), hi = max(start, end)
        let ranges = tokenRanges(in: prose)
        guard ranges.indices.contains(lo), ranges.indices.contains(hi), (2...5).contains(hi - lo + 1) else { return nil }
        let ns = prose as NSString
        guard ranges[lo...hi].allSatisfy({ range in
            ns.substring(with: range).unicodeScalars.contains(where: { CharacterSet.letters.contains($0) })
        }) else { return nil }
        let selected = NSRange(location: ranges[lo].location, length: NSMaxRange(ranges[hi]) - ranges[lo].location)
        let phrase = ns.substring(with: selected).trimmingCharacters(in:
            CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.!?;:\"'“”‘’")))
        guard !phrase.isEmpty else { return nil }

        // Require one actual enclosing sentence; never pick a different
        // occurrence by a fuzzy text search or fabricate a dictionary hit.
        var contexts: [String] = []
        prose.enumerateSubstrings(in: prose.startIndex..<prose.endIndex, options: .bySentences) { _, range, _, _ in
            let contextRange = NSRange(range, in: prose)
            if contextRange.location <= selected.location && NSMaxRange(contextRange) >= NSMaxRange(selected) {
                let context = String(prose[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !context.isEmpty { contexts.append(context) }
            }
        }
        guard contexts.count == 1, let context = contexts.first else { return nil }
        return .init(storyID: storyID, prose: Array(prose.utf8), start: lo, end: hi,
            phrase: phrase, contextSentence: context)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.storyID.utf8.elementsEqual(b.storyID.utf8) && a.prose == b.prose && a.start == b.start && a.end == b.end &&
            a.phrase.utf8.elementsEqual(b.phrase.utf8) && a.contextSentence.utf8.elementsEqual(b.contextSentence.utf8)
    }
}

struct GradedQuizEvidence: Equatable {
    let correct: Int
    let total: Int
    let score: Int

    static func sameQuestions(_ a: [GradedStoryQuestion], _ b: [GradedStoryQuestion]) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { pair in
            let lhs = pair.0, rhs = pair.1
            return lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.prompt.utf8.elementsEqual(rhs.prompt.utf8) &&
                lhs.answerIndex == rhs.answerIndex && lhs.explanation.utf8.elementsEqual(rhs.explanation.utf8) &&
                lhs.options.count == rhs.options.count &&
                zip(lhs.options, rhs.options).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
        }
    }

    static func calculate(questions: [GradedStoryQuestion], answers: [String: Int]) -> Self? {
        guard !questions.isEmpty, answers.count == questions.count,
              Set(questions.map(\.id)).count == questions.count,
              Set(questions.map { Array($0.id.utf8) }).count == questions.count,
              questions.allSatisfy({ q in
                  !q.id.isEmpty && q.options.indices.contains(q.answerIndex) &&
                  answers.keys.contains(where: { $0.utf8.elementsEqual(q.id.utf8) }) &&
                  answers[q.id].map { q.options.indices.contains($0) } == true
              })
        else { return nil }
        let correct = questions.filter { answers[$0.id] == $0.answerIndex }.count
        return .init(correct: correct, total: questions.count,
            score: Int((Double(correct) / Double(questions.count) * 100.0).rounded()))
    }
}

enum GradedReaderWriteOutcome: Equatable {
    case committed
    case alreadyPresent
    case unavailable
    case unconfirmed

    var confirmed: Bool { self == .committed || self == .alreadyPresent }
}

@MainActor
enum GradedReaderOwnedStorage {
    private struct ChunkSnapshot: Equatable {
        let id: [UInt8], phrase: [UInt8], key: [UInt8], context: [UInt8], translation: [UInt8]
        let sourceType: [UInt8], sourceID: [UInt8], state: [UInt8]
        let baseID: Int64?
        let stability: Double, difficulty: Double
        let due: Date, reviewed: Date?, created: Date
        let reps: Int, lapses: Int

        @MainActor init(_ r: ChunkCardRecord) {
            id = Array(r.id.utf8); phrase = Array(r.phrase.utf8); key = Array(r.normalizedKey.utf8)
            context = Array(r.contextSentence.utf8); translation = Array(r.translationL1.utf8)
            sourceType = Array(r.sourceType.utf8); sourceID = Array(r.sourceId.utf8); state = Array(r.vocabState.utf8)
            baseID = r.baseEntryId; stability = r.stabilityDays; difficulty = r.difficulty
            due = r.dueAt; reviewed = r.lastReviewedAt; created = r.createdAt; reps = r.reps; lapses = r.lapses
        }
    }

    private struct ProgressSnapshot: Equatable {
        let id: [UInt8], completed: Bool, score: Int, lastRead: Date, audioDownloaded: Bool
        @MainActor init(_ r: GradedStoryProgressRecord) {
            id = Array(r.storyId.utf8); completed = r.completed; score = r.comprehensionScore
            lastRead = r.lastReadAt; audioDownloaded = r.audioDownloaded
        }
    }

    static func savePhrase(_ selection: GradedPhraseSelection, in container: ModelContainer,
                           now: Date = .now, current: () -> Bool) -> GradedReaderWriteOutcome {
        guard current(), let prose = String(bytes: selection.prose, encoding: .utf8),
              GradedPhraseSelection.capture(storyID: selection.storyID, prose: prose,
                  start: selection.start, end: selection.end) == selection else { return .unavailable }
        let key = TextNormalizer.searchKey(selection.phrase)
        guard !key.isEmpty else { return .unavailable }
        var query = FetchDescriptor<ChunkCardRecord>(predicate: #Predicate { $0.normalizedKey == key })
        query.fetchLimit = 2
        let writer = ModelContext(container)
        writer.autosaveEnabled = false

        let existing: [ChunkCardRecord]
        do { existing = try writer.fetch(query) }
        catch { return .unavailable }
        guard existing.count <= 1, current() else { return .unavailable }
        if let existing = existing.first {
            // Never overwrite a previously scheduled card, reused normalized
            // phrase, different source sentence, translation, or base ID.
            guard existing.phrase.utf8.elementsEqual(selection.phrase.utf8),
                  existing.normalizedKey.utf8.elementsEqual(key.utf8),
                  existing.sourceType == "graded_reader", existing.sourceId.utf8.elementsEqual(selection.storyID.utf8),
                  existing.contextSentence.utf8.elementsEqual(selection.contextSentence.utf8) else { return .unavailable }
            let expected = ChunkSnapshot(existing)
            let reader = ModelContext(container)
            guard current(), let rows = try? reader.fetch(query), rows.count == 1,
                  rows.first.map(ChunkSnapshot.init) == expected, current() else { return .unavailable }
            return .alreadyPresent
        }

        // The phrase is a verified contiguous span of the story, not a
        // dictionary entry. In particular, do not invent a base ID or translation.
        let row = ChunkCardRecord(phrase: selection.phrase, normalizedKey: key, baseEntryId: nil,
            contextSentence: selection.contextSentence, translationL1: "", sourceType: "graded_reader",
            sourceId: selection.storyID, dueAt: now, createdAt: now)
        writer.insert(row)
        let expected = ChunkSnapshot(row)
        guard current() else { writer.rollback(); return .unavailable }
        do { try writer.save() }
        catch { writer.rollback(); return .unconfirmed }
        let reader = ModelContext(container)
        guard current(), let rows = try? reader.fetch(query), rows.count == 1,
              rows.first.map(ChunkSnapshot.init) == expected, current() else { return .unconfirmed }
        return .committed
    }

    static func saveQuiz(storyID: String, questions: [GradedStoryQuestion], answers: [String: Int],
                         in container: ModelContainer, now: Date = .now, current: () -> Bool) -> GradedReaderWriteOutcome {
        guard current(), !storyID.isEmpty, let evidence = GradedQuizEvidence.calculate(questions: questions, answers: answers)
        else { return .unavailable }
        var query = FetchDescriptor<GradedStoryProgressRecord>(predicate: #Predicate { $0.storyId == storyID })
        query.fetchLimit = 2
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let rows: [GradedStoryProgressRecord]
        do { rows = try writer.fetch(query) }
        catch { return .unavailable }
        guard rows.count <= 1, current() else { return .unavailable }
        let record: GradedStoryProgressRecord
        if let existing = rows.first {
            guard existing.storyId.utf8.elementsEqual(storyID.utf8), (0...100).contains(existing.comprehensionScore)
            else { return .unavailable }
            record = existing
            record.completed = true
            record.comprehensionScore = max(record.comprehensionScore, evidence.score)
            record.lastReadAt = now
            // audioDownloaded and all unrelated state are preserved.
        } else {
            record = GradedStoryProgressRecord(storyId: storyID, completed: true,
                comprehensionScore: evidence.score, lastReadAt: now)
            writer.insert(record)
        }
        let expected = ProgressSnapshot(record)
        guard current() else { writer.rollback(); return .unavailable }
        do { try writer.save() }
        catch { writer.rollback(); return .unconfirmed }
        let reader = ModelContext(container)
        guard current(), let found = try? reader.fetch(query), found.count == 1,
              found.first.map(ProgressSnapshot.init) == expected, current() else { return .unconfirmed }
        return .committed
    }
}
