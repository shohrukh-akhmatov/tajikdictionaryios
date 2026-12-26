import XCTest
import CryptoKit
@testable import TajikDictionary

final class DuelPilotP256WireTests: XCTestCase {
    // Exact public synthetic fixture from data eb206b37,
    // git blob 9558e7959e6cbd18b6d9da92bfb9ef07ec902143.
    // Test-only; this key is never a production trust anchor.
    private let fixture = #"""
{
  "kind": "public synthetic P-256 ECDSA-SHA256 interoperability fixture; no private keys or live identities",
  "cryptoVersion": 2,
  "node": "v24.24.0",
  "fixtureClockMs": 1800000000000,
  "fixtures": [
    {
      "platform": "android",
      "mountPublicSpkiBase64url": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAERNdDng4CjwWFXQW8k3bbsuHLDh328uQIR5_NCmf_PtamyZuR2vbrT284PQQZQRPwnr5Txh4IvXBe461FAXWhng",
      "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4",
      "serverPublicSpkiBase64url": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEvfZKIOWeBLeaMmZcIyBTAODJiZ6vImKT7yP9XOfCeAIpkN0N5DixCdxdDO8OV5NEOnlzKxEjc9EUozvSDPNtxA",
      "tuple": {
        "cryptoVersion": 2,
        "purpose": "duel-pilot-registration-bootstrap",
        "enrollmentScope": "owner-approved-closed-test",
        "gameScope": "casual-word-chain-duel",
        "projectId": "zabonomuz",
        "uid": "fixture-owner",
        "appId": "fixture-app-android",
        "installId": "fixture-install",
        "platform": "android",
        "authorityGeneration": "6418533d-476b-4b0f-b116-013dfd62b101",
        "grantId": "6418533d-476b-4b0f-b116-013dfd62b102",
        "challengeId": "6418533d-476b-4b0f-b116-013dfd62b103",
        "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4"
      },
      "challengeUtf8": "[\"jahon/duel-pilot/mount-challenge/v2\",2,\"duel-pilot-registration-bootstrap\",\"owner-approved-closed-test\",\"casual-word-chain-duel\",\"zabonomuz\",\"fixture-owner\",\"fixture-app-android\",\"fixture-install\",\"android\",\"6418533d-476b-4b0f-b116-013dfd62b101\",\"6418533d-476b-4b0f-b116-013dfd62b102\",\"6418533d-476b-4b0f-b116-013dfd62b103\",\"b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4\"]",
      "challengeSha256": "8ba594ab683a10b166efee15d392795b6b853f33e5162182b660632f470d2cbc",
      "mountSignatureBase64url": "MEUCIQD8yVpx3ZxF7IFf2967BnK4pUDIpH-fmUDmF60SdWf0hgIgd7ssacWTrZdty1qy1CAH7B-gHwO9aNkT9U9tTXrlTcU",
      "signedGrant": {
        "grant": {
          "cryptoVersion": 2,
          "purpose": "duel-pilot-registration-bootstrap",
          "enrollmentScope": "owner-approved-closed-test",
          "gameScope": "casual-word-chain-duel",
          "projectId": "zabonomuz",
          "uid": "fixture-owner",
          "appId": "fixture-app-android",
          "installId": "fixture-install",
          "platform": "android",
          "authorityGeneration": "6418533d-476b-4b0f-b116-013dfd62b101",
          "grantId": "6418533d-476b-4b0f-b116-013dfd62b102",
          "challengeId": "6418533d-476b-4b0f-b116-013dfd62b103",
          "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4",
          "pairingId": "6418533d-476b-4b0f-b116-013dfd62b104",
          "pilotApprovalReceiptId": "6418533d-476b-4b0f-b116-013dfd62b105",
          "participationConsentReceiptId": "6418533d-476b-4b0f-b116-013dfd62b106",
          "participationConsentRevision": "fixture-v1",
          "issuedAtMs": 1800000000000,
          "expiresAtMs": 1800000300000
        },
        "signature": "MEQCIG0y30ZgHxoygMSVfPAwHD3YOU7KeiFl64wnOTJzqSlnAiAjQkp8O4-RVhxmMgi--2_pe1HX06onqrI1xYEHzPus_g"
      }
    },
    {
      "platform": "ios",
      "mountPublicSpkiBase64url": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAERNdDng4CjwWFXQW8k3bbsuHLDh328uQIR5_NCmf_PtamyZuR2vbrT284PQQZQRPwnr5Txh4IvXBe461FAXWhng",
      "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4",
      "serverPublicSpkiBase64url": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEvfZKIOWeBLeaMmZcIyBTAODJiZ6vImKT7yP9XOfCeAIpkN0N5DixCdxdDO8OV5NEOnlzKxEjc9EUozvSDPNtxA",
      "tuple": {
        "cryptoVersion": 2,
        "purpose": "duel-pilot-registration-bootstrap",
        "enrollmentScope": "owner-approved-closed-test",
        "gameScope": "casual-word-chain-duel",
        "projectId": "zabonomuz",
        "uid": "fixture-owner",
        "appId": "fixture-app-ios",
        "installId": "fixture-install",
        "platform": "ios",
        "authorityGeneration": "6418533d-476b-4b0f-b116-013dfd62b101",
        "grantId": "6418533d-476b-4b0f-b116-013dfd62b102",
        "challengeId": "6418533d-476b-4b0f-b116-013dfd62b103",
        "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4"
      },
      "challengeUtf8": "[\"jahon/duel-pilot/mount-challenge/v2\",2,\"duel-pilot-registration-bootstrap\",\"owner-approved-closed-test\",\"casual-word-chain-duel\",\"zabonomuz\",\"fixture-owner\",\"fixture-app-ios\",\"fixture-install\",\"ios\",\"6418533d-476b-4b0f-b116-013dfd62b101\",\"6418533d-476b-4b0f-b116-013dfd62b102\",\"6418533d-476b-4b0f-b116-013dfd62b103\",\"b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4\"]",
      "challengeSha256": "98439e5d1b0b625c049bad8045e3f89fff5e10213cfb1cc33663e7ada09f7aab",
      "mountSignatureBase64url": "MEUCIBfLEAETRAMVL81Tjc9hZ-iLq98AzVU3azw9TZJbeVPEAiEA4nQcmWSfzy9uoPJLopWgyPzRKStj1wFTPmVU6jziG8I",
      "signedGrant": {
        "grant": {
          "cryptoVersion": 2,
          "purpose": "duel-pilot-registration-bootstrap",
          "enrollmentScope": "owner-approved-closed-test",
          "gameScope": "casual-word-chain-duel",
          "projectId": "zabonomuz",
          "uid": "fixture-owner",
          "appId": "fixture-app-ios",
          "installId": "fixture-install",
          "platform": "ios",
          "authorityGeneration": "6418533d-476b-4b0f-b116-013dfd62b101",
          "grantId": "6418533d-476b-4b0f-b116-013dfd62b102",
          "challengeId": "6418533d-476b-4b0f-b116-013dfd62b103",
          "mountKeyThumbprint": "b07d8f1f9fa3aee347c20eb8d23b94396dfd4c559a860771758da2145790b0d4",
          "pairingId": "6418533d-476b-4b0f-b116-013dfd62b104",
          "pilotApprovalReceiptId": "6418533d-476b-4b0f-b116-013dfd62b105",
          "participationConsentReceiptId": "6418533d-476b-4b0f-b116-013dfd62b106",
          "participationConsentRevision": "fixture-v1",
          "issuedAtMs": 1800000000000,
          "expiresAtMs": 1800000300000
        },
        "signature": "MEQCIHhUsqTLF8XkFj0QJ0iwM38Rh5Xcv5zbjzDDYw4oe1mGAiB2Vdwv595zpa66R16ElaBAAlsbsCYL43jfa9OBxfCbQw"
      }
    }
  ]
}
"""#

    private func rows() throws -> [[String: Any]] {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
        return try XCTUnwrap(object["fixtures"] as? [[String: Any]])
    }
    private func decode(_ value: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") +
                          String(repeating: "=", count: (4-value.count%4)%4)))
    }
    private func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }
    private func binding(_ tuple: [String: Any], uid: String? = nil) throws -> DuelPilotWire.Binding {
        let originalUID = try XCTUnwrap(tuple["uid"] as? String)
        return .init(profileID: "fixture-local-profile", uid: uid ?? originalUID,
              appID: try XCTUnwrap(tuple["appId"] as? String), installID: try XCTUnwrap(tuple["installId"] as? String),
              authorityGeneration: try XCTUnwrap(tuple["authorityGeneration"] as? String), localGeneration: UUID())
    }
    private func iosRow() throws -> [String: Any] {
        try XCTUnwrap(try rows().first(where: { $0["platform"] as? String == "ios" }))
    }
    func testBothNativeP256GoldenSignaturesAndExactIOSIssueRegister() throws {
        for row in try rows() {
            let challenge = Data(try XCTUnwrap(row["challengeUtf8"] as? String).utf8)
            let mountDER = try decode(XCTUnwrap(row["mountPublicSpkiBase64url"] as? String))
            let sigDER = try decode(XCTUnwrap(row["mountSignatureBase64url"] as? String))
            let serverDER = try decode(XCTUnwrap(row["serverPublicSpkiBase64url"] as? String))
            XCTAssertEqual(DuelPilotWire.sha256(challenge), row["challengeSha256"] as? String)
            XCTAssertEqual(DuelPilotWire.sha256(mountDER), row["mountKeyThumbprint"] as? String)
            let mount = try XCTUnwrap(DuelPilotWire.publicKey(mountDER))
            let sig = try XCTUnwrap(DuelPilotWire.signature(sigDER))
            XCTAssertTrue(mount.isValidSignature(sig, for: challenge))
            let tuple = try XCTUnwrap(row["tuple"] as? [String: Any])
            let owner = try binding(tuple)
            if row["platform"] as? String != "ios" {
                XCTAssertNil(DuelPilotWire.challengeBytes(try data(tuple), binding: owner, mountPublicDER: mountDER))
                continue
            }
            XCTAssertEqual(DuelPilotWire.challengeBytes(try data(tuple), binding: owner, mountPublicDER: mountDER), challenge)
            let proof = try XCTUnwrap(DuelPilotWire.proof(challengeJSON: try data(tuple), binding: owner,
                                                          publicDER: mountDER, signatureDER: sigDER))
            let pin = try XCTUnwrap(DuelPilotWire.ServerPin(approvedDER: serverDER, approvedSHA256: DuelPilotWire.sha256(serverDER)))
            XCTAssertNil(DuelPilotWire.ServerPin(approvedDER: serverDER, approvedSHA256: DuelPilotWire.sha256(mountDER)))
            let token = DuelPilotWire.base64url(Data(repeating: 7, count: 32))
            let issueBody = try XCTUnwrap(DuelPilotWire.issueRequest(token: token, proof: proof, current: { true }))
            let issueEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: issueBody) as? [String: Any])
            let issueFields = try XCTUnwrap(issueEnvelope["data"] as? [String: Any])
            XCTAssertEqual(Set(issueFields.keys), ["token","mountPublicKey","mountSignature"])
            XCTAssertEqual(issueFields["token"] as? String, token)
            XCTAssertNil(DuelPilotWire.issueRequest(token: token+"=", proof: proof, current: { true }))
            XCTAssertNil(DuelPilotWire.issueRequest(token: token, proof: proof, current: { false }))
            let signed = try XCTUnwrap(row["signedGrant"] as? [String: Any])
            let issueReply = try data(["result": ["ok":true, "signedGrant":signed, "replayed":false]])
            let now: Int64 = 1_800_000_000_000
            let issued = try XCTUnwrap(DuelPilotWire.acceptIssue(issueReply, proof: proof, pin: pin,
                                                                 consentRevision: "fixture-v1", nowMs: now, current: { true }))
            XCTAssertNil(DuelPilotWire.acceptIssue(issueReply, proof: proof, pin: pin, consentRevision: "other", nowMs: now, current: { true }))
            XCTAssertNil(DuelPilotWire.acceptIssue(issueReply, proof: proof, pin: pin, consentRevision: "fixture-v1",
                                                   nowMs: now+300_000, current: { true }))
            XCTAssertNil(DuelPilotWire.acceptIssue(issueReply, proof: proof, pin: pin, consentRevision: "fixture-v1",
                                                   nowMs: now, current: { false }))
            let registerBody = try XCTUnwrap(DuelPilotWire.registerRequest(issued, appLang: "tg", pin: pin,
                                                                           consentRevision: "fixture-v1", nowMs: now, current: { true }))
            let register = try XCTUnwrap((try JSONSerialization.jsonObject(with: registerBody) as? [String: Any])?["data"] as? [String: Any])
            XCTAssertEqual(Set(register.keys), ["installId","platform","appLang","signedGrant","mountPublicKey","mountSignature"])
            XCTAssertEqual(register["platform"] as? String, "ios")
            XCTAssertEqual(register["installId"] as? String, owner.installID)
            let epoch = "6418533d-476b-4b0f-b116-013dfd62b199"
            let ack: [String: Any] = ["ok":true,"uid":owner.uid,"installId":owner.installID,"ownerEpoch":epoch,"replayed":true]
            let ackData = try data(["result": ack])
            let receipt = try XCTUnwrap(DuelPilotWire.acceptRegistration(ackData, issued: issued, pin: pin,
                                                                        consentRevision: "fixture-v1", nowMs: now, current: { true }))
            XCTAssertEqual(receipt.binding, owner); XCTAssertEqual(receipt.ownerEpoch, epoch)
            for changes in [["uid":"other"],["installId":"foreign"],["ownerEpoch":"invalid"],["replayed":"true"],["extra":1]] as [[String: Any]] {
                let bad = try data(["result":ack.merging(changes){ _, new in new }])
                XCTAssertNil(DuelPilotWire.acceptRegistration(bad, issued: issued, pin: pin, consentRevision: "fixture-v1", nowMs: now, current: { true }))
            }
            XCTAssertNil(DuelPilotWire.acceptRegistration(try data(ack), issued: issued, pin: pin,
                                                            consentRevision: "fixture-v1", nowMs: now, current: { true }))
            XCTAssertNil(DuelPilotWire.acceptRegistration(ackData, issued: issued, pin: pin,
                                                            consentRevision: "fixture-v1", nowMs: now, current: { false }))
        }
    }

    func testStrictChallengeAndNativeFreshP256Proof() throws {
        let row = try iosRow()
        var tuple = try XCTUnwrap(row["tuple"] as? [String: Any])
        let owner = try binding(tuple)
        let generated = P256.Signing.PrivateKey() // isolated test signer only
        let pub = generated.publicKey.derRepresentation
        tuple["mountKeyThumbprint"] = DuelPilotWire.sha256(pub)
        let json = try data(tuple)
        let challenge = try XCTUnwrap(DuelPilotWire.challengeBytes(json, binding: owner, mountPublicDER: pub))
        let sig = try generated.signature(for: challenge).derRepresentation
        XCTAssertNotNil(DuelPilotWire.proof(challengeJSON: json, binding: owner, publicDER: pub, signatureDER: sig))
        XCTAssertNil(DuelPilotWire.proof(challengeJSON: json, binding: owner, publicDER: pub, signatureDER: sig + Data([0])))
        XCTAssertNil(DuelPilotWire.challengeBytes(json, binding: try binding(tuple, uid: "other"), mountPublicDER: pub))
        for changes in [["cryptoVersion":1],["cryptoVersion":true],["platform":"android"],["projectId":"other"],["extra":1]] as [[String: Any]] {
            XCTAssertNil(DuelPilotWire.challengeBytes(try data(tuple.merging(changes){ _, new in new }), binding: owner, mountPublicDER: pub))
        }
        let duplicate = Data(("{\"cryptoVersion\":2," + String(decoding: json.dropFirst(), as: UTF8.self)).utf8)
        XCTAssertNil(DuelPilotWire.challengeBytes(duplicate, binding: owner, mountPublicDER: pub))
        XCTAssertNil(DuelPilotWire.challengeBytes(json + Data([0x7b]), binding: owner, mountPublicDER: pub))
        XCTAssertNil(DuelPilotWire.publicKey(P384.Signing.PrivateKey().publicKey.derRepresentation))
        XCTAssertNil(DuelPilotWire.signature(Data([0x30,6,2,1,0,2,1,1])))
        XCTAssertNil(DuelPilotWire.signature(Data([0x30,7,2,2,0,1,2,1,1])))
    }
}
