import CryptoKit
import Foundation

/// Offline nickname choices for the Duel UI only. A generated or custom
/// preference is not an identity, account, moderation approval or server grant.
struct DuelNicknameEngine {
    static let fixtureBlobSHA1 = "198c85e753bfab8b9abe44396fc2a42a6fd8ecc1"
    static let pairCount = 10_000
    private static let width = 100
    private static let maximumBytes = 4096
    private static let reserved: Set<String> = [
        "admin", "administrator", "support", "official", "moderator", "system",
        "jahon", "shohlabs", "firebase", "google", "apple", "owner", "bot", "staff", "team"
    ]

    enum LoadError: Error { case missing, invalidFixture }
    enum CustomClassification: String, Equatable {
        case invalid = "INVALID"
        case reviewRequired = "CUSTOM_REVIEW_REQUIRED"
    }

    struct Generated: Equatable {
        let adjectiveIndex: Int
        let nounIndex: Int
        let suffix: Int?
        let text: String
        var pairIndex: Int { adjectiveIndex * DuelNicknameEngine.width + nounIndex }
    }

    private struct Fixture: Decodable {
        let version: Int
        let adjectives: [String]
        let nouns: [String]
    }

    private let adjectives: [String]
    private let nouns: [String]

    static func loadBundled(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "duel_nickname_words.v1", withExtension: "json") else {
            throw LoadError.missing
        }
        // A bounded read of our own immutable, tiny shipped fixture.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        return try Self(fixtureData: data)
    }

    init(fixtureData data: Data) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes,
              Self.gitBlobSHA1(data) == Self.fixtureBlobSHA1,
              let fixture = try? JSONDecoder().decode(Fixture.self, from: data),
              fixture.version == 1, fixture.adjectives.count == Self.width,
              fixture.nouns.count == Self.width,
              Set(fixture.adjectives).count == Self.width, Set(fixture.nouns).count == Self.width,
              fixture.adjectives.allSatisfy({ Self.isCanonicalWord($0, maximum: 12) }),
              fixture.nouns.allSatisfy({ Self.isCanonicalWord($0, maximum: 8) }) else {
            throw LoadError.invalidFixture
        }
        adjectives = fixture.adjectives
        nouns = fixture.nouns
    }

    /// Pin the exact canonical Git blob bytes, not a semantically similar JSON file.
    static func gitBlobSHA1(_ data: Data) -> String {
        var blob = Data("blob \(data.count)\u{0}".utf8)
        blob.append(data)
        return Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private static func isCanonicalWord(_ word: String, maximum: Int) -> Bool {
        let bytes = Array(word.utf8)
        guard (1...maximum).contains(bytes.count), let first = bytes.first, (65...90).contains(first),
              bytes.dropFirst().allSatisfy({ (97...122).contains($0) }) else { return false }
        return !reserved.contains(word.lowercased())
    }

    func compose(adjectiveIndex: Int, nounIndex: Int, suffix: Int? = nil) -> Generated? {
        guard adjectives.indices.contains(adjectiveIndex), nouns.indices.contains(nounIndex),
              suffix.map({ (0...9999).contains($0) }) ?? true else { return nil }
        let digits = suffix.map { String(format: "%04d", Int32($0)) } ?? ""
        return Generated(adjectiveIndex: adjectiveIndex, nounIndex: nounIndex, suffix: suffix,
            text: adjectives[adjectiveIndex] + " " + nouns[nounIndex] + digits)
    }

    func compose(pairIndex: Int, suffix: Int? = nil) -> Generated? {
        guard (0..<Self.pairCount).contains(pairIndex) else { return nil }
        return compose(adjectiveIndex: pairIndex / Self.width, nounIndex: pairIndex % Self.width, suffix: suffix)
    }

    /// Strict canonical spelling and spacing. A user-entered lookalike does
    /// not gain generated-name provenance from case or whitespace rewriting.
    func validateGenerated(_ raw: String) -> Generated? {
        guard raw.utf8.prefix(26).count <= 25 else { return nil }
        let words = raw.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2,
              let adjective = adjectives.firstIndex(of: String(words[0])) else { return nil }
        var nounBytes = Array(words[1].utf8)
        var trailingDigits = [UInt8]()
        while let last = nounBytes.last, Self.isDigit(last) {
            trailingDigits.append(nounBytes.removeLast())
        }
        guard trailingDigits.isEmpty || trailingDigits.count == 4,
              let noun = nouns.firstIndex(of: String(decoding: nounBytes, as: UTF8.self)) else { return nil }
        let suffix = trailingDigits.isEmpty ? nil : Int(String(decoding: trailingDigits.reversed(), as: UTF8.self))
        guard let generated = compose(adjectiveIndex: adjective, nounIndex: noun, suffix: suffix),
              generated.text.utf8.elementsEqual(raw.utf8) else { return nil }
        return generated
    }

    /// Uniform bijection from 0..<9999 onto all pairs except the previous one.
    /// No retries, global cache or dependence on account/install identifiers.
    static func replacementPair(excluding previous: Int, draw: Int) -> Int? {
        guard (0..<pairCount).contains(previous), (0..<(pairCount - 1)).contains(draw) else { return nil }
        return draw >= previous ? draw + 1 : draw
    }

    func generate<R: RandomNumberGenerator>(includingSuffix: Bool = false, using rng: inout R) -> Generated? {
        let index = Int.random(in: 0..<Self.pairCount, using: &rng)
        let suffix = includingSuffix ? Int.random(in: 0...9999, using: &rng) : nil
        return compose(pairIndex: index, suffix: suffix)
    }

    func regenerate<R: RandomNumberGenerator>(excluding previous: String, includingSuffix: Bool = false,
                                              using rng: inout R) -> Generated? {
        guard let prior = validateGenerated(previous) else {
            return generate(includingSuffix: includingSuffix, using: &rng)
        }
        guard let index = Self.replacementPair(excluding: prior.pairIndex,
                  draw: Int.random(in: 0..<(Self.pairCount - 1), using: &rng)) else { return nil }
        let suffix = includingSuffix ? Int.random(in: 0...9999, using: &rng) : nil
        return compose(pairIndex: index, suffix: suffix)
    }

    func generate(includingSuffix: Bool = false) -> Generated? {
        var rng = SystemRandomNumberGenerator()
        return generate(includingSuffix: includingSuffix, using: &rng)
    }

    func regenerate(excluding previous: String, includingSuffix: Bool = false) -> Generated? {
        var rng = SystemRandomNumberGenerator()
        return regenerate(excluding: previous, includingSuffix: includingSuffix, using: &rng)
    }

    /// Syntactic screening only. No custom preference is automatically
    /// public-approved; human/approved moderation remains a separate gate.
    static func classifyCustom(_ raw: String) -> CustomClassification {
        guard raw.utf8.prefix(26).count <= 25 else { return .invalid }
        let words = raw.utf8.split(separator: 32, omittingEmptySubsequences: false)
        guard (1...2).contains(words.count) else { return .invalid }
        for (index, word) in words.enumerated() {
            let minimum = index == 0 ? 2 : 1
            guard (minimum...12).contains(word.count), let first = word.first, isLetter(first) else { return .invalid }
            var digitRun = 0
            for byte in word {
                guard isLetter(byte) || isDigit(byte) else { return .invalid }
                digitRun = isDigit(byte) ? digitRun + 1 : 0
                if digitRun >= 5 { return .invalid }
            }
            var stem = Array(word)
            while let tail = stem.last, isDigit(tail) { stem.removeLast() }
            guard !reserved.contains(String(decoding: stem, as: UTF8.self).lowercased()) else { return .invalid }
        }
        return .reviewRequired
    }

    /// Case-insensitive uniqueness key for an exact, syntactically admitted
    /// name; the real uniqueness claim must be made atomically by the server.
    static func canonicalKey(_ raw: String) -> String? {
        guard classifyCustom(raw) == .reviewRequired else { return nil }
        return raw.lowercased()
    }

    static let changeCooldownMs: Int64 = 1_209_600_000
    private static let maximumSafeTimestamp: Int64 = 9_007_199_254_740_991

    enum ChangeAdvisory: Equatable {
        case invalid
        case initialPreviewOnly
        case unchanged
        case unknown
        case wait(untilMs: Int64)
        case mayRequest
    }

    /// Evaluate only when opening the selection UI or attempting a change.
    /// Local wall time and a cached server timestamp are advisory; even
    /// mayRequest is not an authorization, uniqueness claim or success.
    static func changeAdvisory(proposed: String, confirmedCurrent: String?,
                               serverNextChangeAtMs: Int64?, localNowMs: Int64?) -> ChangeAdvisory {
        guard let proposedKey = canonicalKey(proposed) else { return .invalid }
        guard let confirmedCurrent else { return .initialPreviewOnly }
        guard let currentKey = canonicalKey(confirmedCurrent) else { return .unknown }
        if proposedKey == currentKey { return .unchanged }
        guard let cutoff = serverNextChangeAtMs, let now = localNowMs,
              (0...maximumSafeTimestamp).contains(cutoff), (0...maximumSafeTimestamp).contains(now) else { return .unknown }
        return now < cutoff ? .wait(untilMs: cutoff) : .mayRequest
    }

}
