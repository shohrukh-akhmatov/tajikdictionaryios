import Foundation
import CryptoKit

/// Source-only neutral pilot proof. No URL, signup, provider mount or default
/// trust anchor. Only an explicitly authorized provisional owner may use it.
enum DuelPilotWire {
    private static let challengeDomain = "jahon/duel-pilot/mount-challenge/v2"
    private static let grantDomain = "jahon/duel-pilot/server-grant/v2"
    private static let tupleKeys = ["cryptoVersion", "purpose", "enrollmentScope", "gameScope", "projectId", "uid", "appId", "installId", "platform", "authorityGeneration", "grantId", "challengeId", "mountKeyThumbprint"]
    private static let grantKeys = tupleKeys + ["pairingId", "pilotApprovalReceiptId", "participationConsentReceiptId", "participationConsentRevision", "issuedAtMs", "expiresAtMs"]
    private static let spkiPrefix: [UInt8] = [0x30,0x59,0x30,0x13,0x06,0x07,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07,0x03,0x42,0x00,0x04]
    private static let order: [UInt8] = [0xff,0xff,0xff,0xff,0x00,0x00,0x00,0x00,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xbc,0xe6,0xfa,0xad,0xa7,0x17,0x9e,0x84,0xf3,0xb9,0xca,0xc2,0xfc,0x63,0x25,0x51]
    private static let maxTime: Int64 = 9_007_199_254_740_991

    struct Binding: Codable, Equatable, Sendable {
        let profileID: String
        let uid: String
        let appID: String
        let installID: String
        let authorityGeneration: String
        let localGeneration: UUID
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.profileID.utf8.elementsEqual(rhs.profileID.utf8) &&
                lhs.uid == rhs.uid && lhs.appID == rhs.appID && lhs.installID == rhs.installID &&
                lhs.authorityGeneration == rhs.authorityGeneration && lhs.localGeneration == rhs.localGeneration
        }
        var valid: Bool {
            !profileID.isEmpty && profileID.utf8.count <= 128 &&
            DuelPilotWire.pathID(uid) && DuelPilotWire.pathID(appID) &&
            DuelPilotWire.pathID(installID) && installID.utf8.count >= 8 &&
            DuelPilotWire.uuid4(authorityGeneration)
        }
    }

    /// Explicit configuration only. A future approved provider must supply
    /// its independently approved bundled fingerprint and public key, never
    /// a key received in an invitation, grant, remote config or test fixture.
    struct ServerPin: Sendable {
        fileprivate let der: Data
        init?(approvedDER: Data, approvedSHA256: String) {
            guard DuelPilotWire.sha256(approvedDER) == approvedSHA256,
                  DuelPilotWire.publicKey(approvedDER) != nil else { return nil }
            der = approvedDER
        }
    }

    // Strict, bounded, ASCII-only protocol JSON. All server wire fields are
    // constrained identifiers, integers, booleans or nested exact objects.
    // In contrast to JSONSerialization this rejects duplicate keys and escapes.
    fileprivate indirect enum Value: Equatable, Sendable {
        case text(String), number(Int64), boolean(Bool), object([String: Value])
        var text: String? { if case .text(let value) = self { return value }; return nil }
        var number: Int64? { if case .number(let value) = self { return value }; return nil }
        var bool: Bool? { if case .boolean(let value) = self { return value }; return nil }
        var object: [String: Value]? { if case .object(let value) = self { return value }; return nil }
        var serialized: String {
            switch self {
            case .text(let value): return "\"" + value + "\""
            case .number(let value): return String(value)
            case .boolean(let value): return value ? "true" : "false"
            case .object(let value):
                return "{" + value.keys.sorted().map { "\"" + $0 + "\":" + value[$0]!.serialized }.joined(separator: ",") + "}"
            }
        }
    }
    private struct Scanner {
        let bytes: [UInt8]
        var i = 0
        mutating func space() { while i < bytes.count && [9,10,13,32].contains(bytes[i]) { i += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            space(); guard i < bytes.count, bytes[i] == byte else { return false }; i += 1; return true
        }
        mutating func string() -> String? {
            guard take(34) else { return nil }
            let start = i
            while i < bytes.count && bytes[i] != 34 {
                guard bytes[i] >= 32, bytes[i] < 127, bytes[i] != 92, i-start < 1024 else { return nil }
                i += 1
            }
            guard i < bytes.count else { return nil }
            let value = String(decoding: bytes[start..<i], as: UTF8.self)
            i += 1; return value
        }
        mutating func literal(_ value: String) -> Bool {
            let suffix = Array(value.utf8)
            guard i + suffix.count <= bytes.count, bytes[i..<i+suffix.count].elementsEqual(suffix) else { return false }
            i += suffix.count; return true
        }
        mutating func value(depth: Int) -> Value? {
            space(); guard i < bytes.count, depth <= 4 else { return nil }
            switch bytes[i] {
            case 34: return string().map(Value.text)
            case 123:
                i += 1
                var result: [String: Value] = [:]
                if take(125) { return .object(result) }
                while result.count < 32 {
                    guard let key = string(), !key.isEmpty, result[key] == nil,
                          take(58), let child = value(depth: depth + 1) else { return nil }
                    result[key] = child
                    if take(125) { return .object(result) }
                    guard take(44) else { return nil }
                }
                return nil
            case 116: return literal("true") ? .boolean(true) : nil
            case 102: return literal("false") ? .boolean(false) : nil
            case 48...57:
                let start = i
                while i < bytes.count, (48...57).contains(bytes[i]) {
                    i += 1; if i-start > 16 { return nil }
                }
                guard i-start == 1 || bytes[start] != 48,
                      let n = Int64(String(decoding: bytes[start..<i], as: UTF8.self)),
                      n <= DuelPilotWire.maxTime else { return nil }
                return .number(n)
            default: return nil
            }
        }
    }
    private static func parse(_ data: Data) -> [String: Value]? {
        guard !data.isEmpty, data.count <= 8_192 else { return nil }
        var scanner = Scanner(bytes: Array(data))
        guard let result = scanner.value(depth: 0)?.object else { return nil }
        scanner.space()
        return scanner.i == scanner.bytes.count ? result : nil
    }
    private static func exact(_ fields: [String: Value], _ keys: [String]) -> Bool {
        fields.count == keys.count && keys.allSatisfy { fields[$0] != nil }
    }
    private static func pathID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value != "." && value != ".." &&
            !(value.count >= 4 && value.hasPrefix("__") && value.hasSuffix("__")) &&
            value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [46,95,58,45].contains($0) }
    }
    private static func uuid4(_ value: String) -> Bool {
        let b = Array(value.utf8)
        guard b.count == 36, b[14] == 52, [56,57,97,98].contains(b[19]) else { return false }
        return b.indices.allSatisfy { [8,13,18,23].contains($0) ? b[$0] == 45 : (48...57).contains(b[$0]) || (97...102).contains(b[$0]) }
    }
    static func sha256(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func base64url(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private static func bytes(_ value: String, min: Int, max: Int) -> Data? {
        guard value.utf8.count <= (max*4+2)/3, value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              let decoded = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4-value.utf8.count%4)%4)),
              (min...max).contains(decoded.count), base64url(decoded) == value else { return nil }
        return decoded
    }
    static func publicKey(_ der: Data) -> P256.Signing.PublicKey? {
        guard der.count == 91, der.starts(with: spkiPrefix),
              let key = try? P256.Signing.PublicKey(derRepresentation: der), key.derRepresentation == der else { return nil }
        return key
    }
    static func signature(_ der: Data) -> P256.Signing.ECDSASignature? {
        let b = Array(der)
        guard (8...72).contains(b.count), b[0] == 0x30, Int(b[1]) == b.count-2 else { return nil }
        var i = 2
        for _ in 0..<2 {
            guard i + 2 <= b.count, b[i] == 2 else { return nil }
            let n = Int(b[i+1]); i += 2
            guard (1...33).contains(n), i+n <= b.count, b[i]&0x80 == 0,
                  !(n > 1 && b[i] == 0 && b[i+1]&0x80 == 0) else { return nil }
            let scalar = Array(b[i..<i+n].drop(while: { $0 == 0 }))
            guard !scalar.isEmpty, scalar.count <= 32,
                  scalar.count < 32 || scalar.lexicographicallyPrecedes(order) else { return nil }
            i += n
        }
        guard i == b.count else { return nil }
        return try? P256.Signing.ECDSASignature(derRepresentation: der)
    }
    private static func transcript(_ domain: String, _ fields: [String: Value], _ keys: [String]) -> Data {
        Data(("[" + ([Value.text(domain)] + keys.map { fields[$0]! }).map(\.serialized).joined(separator: ",") + "]").utf8)
    }
    private static func tupleValid(_ fields: [String: Value], binding: Binding, thumbprint: String) -> Bool {
        binding.valid && fields["cryptoVersion"] == .number(2) &&
            fields["purpose"] == .text("duel-pilot-registration-bootstrap") &&
            fields["enrollmentScope"] == .text("owner-approved-closed-test") &&
            fields["gameScope"] == .text("casual-word-chain-duel") &&
            fields["projectId"] == .text("zabonomuz") && fields["platform"] == .text("ios") &&
            fields["uid"] == .text(binding.uid) && fields["appId"] == .text(binding.appID) &&
            fields["installId"] == .text(binding.installID) && fields["authorityGeneration"] == .text(binding.authorityGeneration) &&
            fields["mountKeyThumbprint"] == .text(thumbprint) &&
            fields["grantId"]?.text.map(uuid4) == true && fields["challengeId"]?.text.map(uuid4) == true &&
            fields["grantId"] != fields["challengeId"]
    }
    struct Proof: Sendable {
        fileprivate let fields: [String: Value]
        fileprivate let binding: Binding
        fileprivate let publicDER: Data
        fileprivate let signatureDER: Data
    }
    /// Exact challenge bytes are shared with the backend synthetic fixture.
    static func challengeBytes(_ json: Data, binding: Binding, mountPublicDER: Data) -> Data? {
        guard let f = parse(json), exact(f, tupleKeys), publicKey(mountPublicDER) != nil,
              tupleValid(f, binding: binding, thumbprint: sha256(mountPublicDER)) else { return nil }
        return transcript(challengeDomain, f, tupleKeys)
    }
    static func proof(challengeJSON: Data, binding: Binding, publicDER: Data, signatureDER: Data) -> Proof? {
        guard let fields = parse(challengeJSON), let message = challengeBytes(challengeJSON, binding: binding, mountPublicDER: publicDER),
              let key = publicKey(publicDER), let sig = signature(signatureDER),
              key.isValidSignature(sig, for: message) else { return nil }
        return Proof(fields: fields, binding: binding, publicDER: publicDER, signatureDER: signatureDER)
    }
    private static func envelope(_ fields: [String: Value]) -> Data {
        Data(Value.object(["data": .object(fields)]).serialized.utf8)
    }
    static func issueRequest(token: String, proof: Proof, current: () -> Bool) -> Data? {
        guard current(), bytes(token, min: 32, max: 32) != nil else { return nil }
        let data = envelope(["token": .text(token), "mountPublicKey": .text(base64url(proof.publicDER)),
                             "mountSignature": .text(base64url(proof.signatureDER))])
        return current() ? data : nil
    }
    struct IssuedGrant: Sendable {
        fileprivate let signed: [String: Value]
        fileprivate let proof: Proof
        let replayed: Bool
    }
    private static func accepts(_ signed: [String: Value], proof: Proof, pin: ServerPin, consentRevision: String, nowMs: Int64) -> Bool {
        guard exact(signed, ["grant","signature"]), let grant = signed["grant"]?.object,
              exact(grant, grantKeys), tupleKeys.allSatisfy({ grant[$0] == proof.fields[$0] }),
              pathID(consentRevision), grant["participationConsentRevision"] == .text(consentRevision),
              let pairing = grant["pairingId"]?.text, uuid4(pairing),
              grant["pairingId"] != grant["grantId"], grant["pairingId"] != grant["challengeId"],
              grant["pilotApprovalReceiptId"]?.text.map(uuid4) == true,
              grant["participationConsentReceiptId"]?.text.map(uuid4) == true,
              let issued = grant["issuedAtMs"]?.number, let expires = grant["expiresAtMs"]?.number,
              issued > 0, expires > issued, expires-issued <= 300_000, (issued..<expires).contains(nowMs),
              let encoded = signed["signature"]?.text, let der = bytes(encoded, min: 8, max: 72),
              let sig = signature(der), let key = publicKey(pin.der) else { return false }
        return key.isValidSignature(sig, for: transcript(grantDomain, grant, grantKeys))
    }
    /// The real callable envelope is exactly {"result": {...}}. Never accept
    /// an unwrapped or partially valid response as a successful issue.
    static func acceptIssue(_ data: Data, proof: Proof, pin: ServerPin, consentRevision: String,
                            nowMs: Int64, current: () -> Bool) -> IssuedGrant? {
        guard current(), let root = parse(data), exact(root, ["result"]),
              let result = root["result"]?.object, exact(result, ["ok","signedGrant","replayed"]),
              result["ok"] == .boolean(true), let replayed = result["replayed"]?.bool,
              let signed = result["signedGrant"]?.object,
              accepts(signed, proof: proof, pin: pin, consentRevision: consentRevision, nowMs: nowMs),
              current() else { return nil }
        return IssuedGrant(signed: signed, proof: proof, replayed: replayed)
    }
    static func registerRequest(_ issued: IssuedGrant, appLang: String, pin: ServerPin,
                                consentRevision: String, nowMs: Int64, current: () -> Bool) -> Data? {
        guard current(), ["en","ru","tg","uz"].contains(appLang),
              accepts(issued.signed, proof: issued.proof, pin: pin, consentRevision: consentRevision, nowMs: nowMs) else { return nil }
        let proof = issued.proof
        let data = envelope(["installId": .text(proof.binding.installID), "platform": .text("ios"), "appLang": .text(appLang),
                             "signedGrant": .object(issued.signed), "mountPublicKey": .text(base64url(proof.publicDER)),
                             "mountSignature": .text(base64url(proof.signatureDER))])
        return current() ? data : nil
    }
    struct RegistrationReceipt: Equatable, Sendable {
        let binding: Binding
        let ownerEpoch: String
        let replayed: Bool
    }
    /// Verified registration ACK is NOT a gameplay/provider receipt.
    static func acceptRegistration(_ data: Data, issued: IssuedGrant, pin: ServerPin, consentRevision: String,
                                   nowMs: Int64, current: () -> Bool) -> RegistrationReceipt? {
        guard current(), accepts(issued.signed, proof: issued.proof, pin: pin, consentRevision: consentRevision, nowMs: nowMs),
              let root = parse(data), exact(root, ["result"]), let result = root["result"]?.object,
              exact(result, ["ok","uid","installId","ownerEpoch","replayed"]),
              result["ok"] == .boolean(true), result["uid"] == .text(issued.proof.binding.uid),
              result["installId"] == .text(issued.proof.binding.installID),
              let epoch = result["ownerEpoch"]?.text, uuid4(epoch), let replayed = result["replayed"]?.bool,
              current() else { return nil }
        return RegistrationReceipt(binding: issued.proof.binding, ownerEpoch: epoch, replayed: replayed)
    }
}
