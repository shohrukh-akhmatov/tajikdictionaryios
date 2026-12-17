#if DEBUG
import CryptoKit
import Foundation

/// Owner-local fixture only. No private search aliases are compiled into the app.
@MainActor
enum TodayPrivateLookup {
    static let resourceName = "lu01_lookup.private.v1"
    private static let expectedSHA = "eba9c82a971daa6e11e374e4513d60f3d21a2949253ac755e1b96b7f0b8dbd34"
    private static let lessonSHA = "b51feffc2911eb4e9e7eb2d67995bc6f352e380f975687321c04a5f6dc18e476"

    struct Scope: Equatable {
        let profileBytes: Data
        let activation: UUID
        let directionEpoch: UUID
    }

    struct Document: Decodable {
        let schema_version: Int
        let scope, phrase_id: String
        let phrase_revision: Int
        let direction: String
        let aliases: [String]
        let lesson_id, lesson_sha256: String
    }

    // English-to-Tajik fixture is available within the English/Tajik dictionary
    // pair only. The separate learning-game studyMode is not this lookup mode.
    static func directionEpoch(settings: SettingsStore) -> UUID? {
        settings.mode == .tjEn ? settings.privateTodayDictionaryModeEpoch : nil
    }

    static func currentScope(settings: SettingsStore) -> Scope? {
        let id = settings.activeProfileId
        guard let directionEpoch = Self.directionEpoch(settings: settings),
              settings.activeProfile.id.utf8.elementsEqual(id.utf8),
              settings.profiles.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }),
              let candidate = TodayPrivateDebugInput.load(profileID: id, isChild: settings.activeProfile.isChild),
              digest(candidate.data) == lessonSHA,
              candidate.expected.lessonID == approved?.lesson_id else { return nil }
        return Scope(profileBytes: Data(id.utf8), activation: settings.privateTodayActivation,
                     directionEpoch: directionEpoch)
    }

    static func match(_ query: String, settings: SettingsStore) -> Scope? {
        guard query.utf16.count <= 256, let document = approved,
              let scope = currentScope(settings: settings) else { return nil }
        return matches(query, aliases: document.aliases) ? scope : nil
    }

    static func matches(_ query: String, aliases: [String]) -> Bool {
        let normalized = normalize(query)
        return !normalized.isEmpty && aliases.contains { normalize($0) == normalized }
    }

    private static let approved: Document? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "json"),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, (1...8_192).contains(count),
              let data = try? Data(contentsOf: url), data.count == count, digest(data) == expectedSHA,
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schema_version == 1, document.scope == "owner_local_debug_only",
              document.phrase_revision == 1, document.direction == "en-tg",
              document.phrase_id == "phrase.en-tg.i-would-like-to.polite-request",
              document.lesson_id == "zt07.en.a2.request.v1", document.lesson_sha256 == lessonSHA,
              canonicalAliases(document.aliases) != nil else { return nil }
        return document
    }()

    static func canonicalAliases(_ raw: [String]) -> Set<String>? {
        guard raw.count == 3, Set(raw.map { Data($0.utf8) }).count == 3,
              raw.allSatisfy({ (1...128).contains($0.utf16.count) }) else { return nil }
        let aliases = Set(raw.map(normalize))
        guard aliases.count == 2, aliases.allSatisfy({
            $0.range(of: #"^[a-z]+(?:[ '][a-z]+)*$"#,
                     options: .regularExpression) != nil
        }) else { return nil }
        return aliases
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The vetted fixture contains only English words and the two reviewed apostrophe forms.
    /// Keep the allowlist and whitespace rules identical in the Android Debug matcher.
    private static func normalize(_ value: String) -> String {
        var result = ""
        var pendingSpace = false
        for scalar in value.unicodeScalars {
            let code = scalar.value
            switch code {
            case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                pendingSpace = !result.isEmpty
                continue
            default:
                break
            }
            let mapped: UnicodeScalar
            switch code {
            case 0x0041...0x005A:
                guard let lower = UnicodeScalar(code + 0x20) else { return "" }
                mapped = lower
            case 0x0061...0x007A, 0x0027:
                mapped = scalar
            case 0x2019:
                mapped = "'"
            default:
                return ""
            }
            if pendingSpace { result.append(" "); pendingSpace = false }
            result.unicodeScalars.append(mapped)
        }
        return result
    }
}
#endif
