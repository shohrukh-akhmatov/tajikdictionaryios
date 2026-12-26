import Foundation

struct CasualDuelRoom: Decodable {
    let room, status, code, issue, letter, reason: String
    let ready, mine, won: Bool
    let seq, remaining, myMs, theirMs: Int
    let words, revoked: [String]
    var live: Bool { ["waiting", "ready", "active"].contains(status) }

    var isValid: Bool {
        (live || status == "finished" || status == "cancelled")
            && words.count == seq && (0...30000).contains(myMs) && (0...30000).contains(theirMs)
            && (status != "active" || (letter.utf8.count == 1 && letter.utf8.allSatisfy { (97...122).contains($0) }))
            && words.allSatisfy { $0 == "…" || DuelWordV2Wire.isCanonicalWord($0) }
    }

    func permits(_ word: String, engine: DuelWordEngine) -> Bool {
        guard status == "active", mine else { return false }
        let denied = Set(revoked)
        func lemma(_ value: String, _ first: String, used: Set<Int64> = []) -> Int64? {
            guard case let .accepted(_, _, id, _, _, _, _, _)? = engine.validatePinnedWordV2(
                word: value, requiredLetter: first, usedLemmaIds: used, minLength: 2,
                topicFilter: "", revokedFormIds: denied) else { return nil }
            return id
        }
        let used = Set(words.compactMap { lemma($0, String($0.prefix(1))) })
        return lemma(word, letter, used: used) != nil
    }
}
