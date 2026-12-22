import Foundation

/// Single source of truth for the user-visible brand and deep-link schemes.
/// To rename the app, change `appDisplayName` (and the store listing) only.
enum BrandConfig {
    static let appDisplayName = "Jahon"
    static let deepLinkScheme = "zabonomuz"
    static let legacyScheme = "tajikdictionary"
    static let appShareURL = "https://zabonomuz.app"
}

/// Opaque private-call bearer value. This is syntax admission only: the
/// trusted issuer/claim service must prove random issuance and eligibility.
/// Deliberately no public raw accessor, Codable, or unredacted description.
struct PrivateCallCapability: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    fileprivate let canonical: String

    func acceptanceBody(_ request: PrivateCallCreateRequest) -> Data {
        Data(#"{"token":"\#(canonical)","requestId":"\#(request.requestId)","lexiconVersion":"\#(request.lexiconVersion)"}"#.utf8)
    }

    fileprivate init?(_ raw: String) {
        guard raw.utf8.count == 43, raw.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        let standard = raw.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + "="
        guard let bytes = Data(base64Encoded: standard), bytes.count == 32 else { return nil }
        let reencoded = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard reencoded.utf8.elementsEqual(raw.utf8) else { return nil }
        canonical = raw
    }

    var description: String { "<private challenge capability>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["redacted": true]) }
}

/// Strict ingress classification only. Social routes remain dormant until the
/// corresponding web fallback, consent preview and authenticated backend are ready.
enum AppLinkRoute: Equatable {
    enum InviteFormat: String, CaseIterable {
        case escalating, threeLives = "three_lives", classic, async24h = "async_24h"
    }

    case dictionaryEntry(Int64)
    case canonicalWord(Int64)
    case lookup(String)
    case grammar(String?)
    case watch(String?)
    case practice
    case duelsBoard
    case duel(code: String, format: InviteFormat, referral: String?)
    case legacyDuel(code: String, format: InviteFormat?)
    case privateCall(PrivateCallCapability)
    case referral(String)
    case weeklyChallenge(String)
}

enum StrictAppLinks {
    static let canonicalHost = "jahon.web.app"
    private static let oldContentHost = "zabonomuz.app"
    private static let oldShareHost = "shohrukh-akhmatov.github.io"
    private static let inviteAlphabet = Set("23456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    static func parse(_ url: URL) -> AppLinkRoute? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme, let host = c.host,
              c.user == nil, c.password == nil, c.port == nil else { return nil }
        // Compare the raw authority as well; URLComponents alone may normalize it.
        let prefix = "\(scheme)://"
        let raw = url.absoluteString
        guard raw.utf8.count <= 2048, raw.hasPrefix(prefix), !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let authority = raw.dropFirst(prefix.count).prefix { !"/?#".contains($0) }
        guard authority == host else { return nil }
        let path = c.percentEncodedPath
        guard !path.contains("%"), !path.contains("\\"), !path.contains(".") else { return nil }

        // Only the exact private route carries a bearer, and only as a
        // fragment (never sent in the Hosting HTTP path or query). All other
        // routes retain the existing strict fragment prohibition.
        if scheme == "https", host == canonicalHost, path == "/duel/private" {
            guard let fields = asciiQuery(c.percentEncodedQuery), fields.count == 2,
                  fields["lang"] == "en", fields["fmt"] == "classic",
                  let fragment = c.percentEncodedFragment, fragment.hasPrefix("p-"),
                  raw.hasSuffix("#" + fragment),
                  let capability = PrivateCallCapability(String(fragment.dropFirst(2))) else { return nil }
            return .privateCall(capability)
        }
        guard c.fragment == nil, c.percentEncodedFragment == nil else { return nil }

        if scheme == "https", host == canonicalHost {
            guard let fields = asciiQuery(c.percentEncodedQuery),
                  let parts = pathParts(path), parts.count == 2 else { return nil }
            return canonical(route: parts[0], value: parts[1], fields: fields)
        }

        // Compatibility is intentionally limited to the old app's own origins.
        if scheme == "https", host == oldShareHost,
           path == "/tajikdictionary/download/",
           let fields = asciiQuery(c.percentEncodedQuery), fields.count == 1,
           let challenge = fields["c"], validChallenge(challenge) {
            return .weeklyChallenge(challenge)
        }
        if scheme == "https", host == oldContentHost {
            guard let parts = pathParts(path), !parts.isEmpty, parts.count <= 2,
                  c.percentEncodedQuery == nil else { return nil }
            return content(route: parts[0], value: parts.count == 2 ? parts[1] : nil)
        }
        guard scheme == BrandConfig.deepLinkScheme || scheme == BrandConfig.legacyScheme,
              let parts = pathParts(path), parts.count <= 1 else { return nil }
        let value = parts.first
        if host == "lookup" {
            guard value == nil, let query = c.queryItems, query.count == 1,
                  query[0].name == "q", let q = query[0].value,
                  !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  q.utf8.count <= 256, !q.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return .lookup(q)
        }
        guard let fields = asciiQuery(c.percentEncodedQuery) else { return nil }
        switch host {
        case "entry":
            guard fields.isEmpty, let value, let id = positiveID(value) else { return nil }
            return .dictionaryEntry(id)
        case "practice":
            return value == nil && fields.isEmpty ? .practice : nil
        case "duels":
            return value == nil && fields.isEmpty ? .duelsBoard : nil
        case "duel":
            guard let value, value.utf8.count == 6,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  fields.keys.allSatisfy({ $0 == "lang" || $0 == "fmt" }),
                  fields["lang"] == nil || fields["lang"] == "en" else { return nil }
            let format = fields["fmt"].flatMap(AppLinkRoute.InviteFormat.init(rawValue:))
            guard fields["fmt"] == nil || format != nil else { return nil }
            return .legacyDuel(code: value.uppercased(), format: format)
        case "r":
            guard fields.isEmpty, let value, validReferral(value) else { return nil }
            return .referral(value.uppercased())
        case "c":
            guard fields.isEmpty, let value, validChallenge(value) else { return nil }
            return .weeklyChallenge(value)
        default:
            guard fields.isEmpty else { return nil }
            return content(route: host, value: value)
        }
    }

    private static func canonical(route: String, value: String, fields: [String: String]) -> AppLinkRoute? {
        switch route {
        case "duel":
            guard fields.keys.allSatisfy({ ["lang", "fmt", "ref"].contains($0) }),
                  fields["lang"] == "en", let rawFormat = fields["fmt"],
                  let format = AppLinkRoute.InviteFormat(rawValue: rawFormat),
                  let code = canonicalInviteCode(value),
                  fields["ref"].map(validReferral) ?? true else { return nil }
            return .duel(code: code, format: format, referral: fields["ref"]?.uppercased())
        case "r":
            return fields.isEmpty && validReferral(value) ? .referral(value.uppercased()) : nil
        case "c":
            // CRC-checked classification only, never consent or import.
            return fields.isEmpty && validChallenge(value) ? .weeklyChallenge(value) : nil
        case "w":
            guard fields.keys.allSatisfy({ $0 == "ref" }),
                  fields["ref"].map(validReferral) ?? true,
                  let id = positiveID(value) else { return nil }
            return .canonicalWord(id) // Pending only; a ref never changes local attribution.
        default: return nil
        }
    }

    private static func content(route: String, value: String?) -> AppLinkRoute? {
        guard value.map(validContentID) ?? true else { return nil }
        if route == "grammar" { return .grammar(value) }
        if route == "watch" { return .watch(value) }
        return nil
    }

    private static func pathParts(_ path: String) -> [String]? {
        if path.isEmpty { return [] }
        guard path.hasPrefix("/"), path != "/" else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.allSatisfy { !$0.isEmpty } ? parts : nil
    }

    private static func asciiQuery(_ query: String?) -> [String: String]? {
        guard let query else { return [:] }
        guard !query.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for item in query.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = item.split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty,
                  pair.allSatisfy({ $0.utf8.allSatisfy { isASCIIAlnum($0) || $0 == 45 || $0 == 95 } }) else { return nil }
            let key = String(pair[0])
            guard fields[key] == nil else { return nil }
            fields[key] = String(pair[1])
        }
        return fields
    }

    private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func validContentID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 &&
            value.utf8.allSatisfy { isASCIIAlnum($0) || $0 == 45 || $0 == 95 }
    }

    private static func positiveID(_ value: String) -> Int64? {
        guard let first = value.utf8.first, (49...57).contains(first), value.utf8.count <= 19,
              value.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int64(value), id > 0 else { return nil }
        return id
    }

    private static func validReferral(_ value: String) -> Bool {
        value.utf8.count == 9 && value.utf8.allSatisfy { isASCIIAlnum($0) || $0 == 45 } &&
            value.uppercased().hasPrefix("ZB-") &&
            value.utf8.dropFirst(3).allSatisfy(isASCIIAlnum)
    }

    private static func validChallenge(_ value: String) -> Bool {
        // Bounded syntax, then the existing pure CRC and semantic decoder.
        guard value.utf8.count <= 180, value.uppercased().hasPrefix("TJ1-") else { return false }
        let groups = value.dropFirst(4).split(separator: "-", omittingEmptySubsequences: false)
        guard !groups.isEmpty, groups.allSatisfy({
            (1...4).contains($0.utf8.count) && $0.utf8.allSatisfy { isASCIIAlnum($0) }
        }) else { return false }
        if case .success = WeeklyChallengeEngine.decode(value) { return true }
        return false
    }

    private static func canonicalInviteCode(_ value: String) -> String? {
        let groups = value.split(separator: "-", omittingEmptySubsequences: false)
        guard (groups.count == 1 && groups[0].utf8.count == 6) ||
                (groups.count == 2 && groups.allSatisfy { $0.utf8.count == 3 }) else { return nil }
        return normalizedInvite(value, allowSpaces: false)
    }

    static func normalizedInvite(_ raw: String, allowSpaces: Bool = true) -> String? {
        guard (6...12).contains(raw.utf8.count), raw.utf8.allSatisfy({
            isASCIIAlnum($0) || $0 == 45 || (allowSpaces && $0 == 32)
        }) else { return nil }
        let code = raw.replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "").uppercased()
        return code.utf8.count == 6 && code.utf8.allSatisfy(inviteAlphabet.contains) ? code : nil
    }

    // Pure target construction for an externally issued capability only.
    // There is deliberately no generator, share caller, acceptance or storage.
    static func canonicalPrivateCallURL(capability raw: String, isChild: Bool) -> URL? {
        guard !isChild, let capability = PrivateCallCapability(raw) else { return nil }
        var c = URLComponents()
        c.scheme = "https"
        c.host = canonicalHost
        c.path = "/duel/private"
        c.queryItems = [.init(name: "lang", value: "en"), .init(name: "fmt", value: "classic")]
        c.fragment = "p-\(capability.canonical)"
        return c.url
    }

    // Pure target URL construction, deliberately not called by any share UI.
    static func canonicalDuelURL(code raw: String, format: AppLinkRoute.InviteFormat,
                                 referral: String?, isChild: Bool) -> URL? {
        guard !isChild, let code = normalizedInvite(raw),
              referral.map(validReferral) ?? true else { return nil }
        var c = URLComponents()
        c.scheme = "https"
        c.host = canonicalHost
        c.path = "/duel/\(code)"
        c.queryItems = [.init(name: "lang", value: "en"), .init(name: "fmt", value: format.rawValue)]
        if let referral { c.queryItems?.append(.init(name: "ref", value: referral.uppercased())) }
        return c.url
    }

    static func canonicalWordURL(id: Int64, referral: String?, isChild: Bool) -> URL? {
        guard id > 0, isChild || (referral.map(validReferral) ?? true) else { return nil }
        var c = URLComponents()
        c.scheme = "https"
        c.host = canonicalHost
        c.path = "/w/\(id)"
        if !isChild, let referral { c.queryItems = [.init(name: "ref", value: referral.uppercased())] }
        return c.url
    }
}
