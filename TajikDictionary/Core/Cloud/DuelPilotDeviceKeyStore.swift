import Foundation
import CryptoKit
import Security

/// Purpose-specific, explicitly created provisional mount key. This is not
/// the old Firebase refresh-token store, and it grants no online authority.
/// No UI or network path invokes this provider before the pilot is approved.
actor DuelPilotDeviceKeyStore {
    private static let service = "tj.tajikdictionary.duel-pilot.mount.p256.v2"
    private struct Record: Codable {
        let version: Int
        let binding: DuelPilotWire.Binding
        // Secure Enclave's opaque device-bound representation, not raw private
        // key bytes. No software fallback or backup migration is automatic.
        let opaqueKey: Data
        let publicDER: Data
    }
    private enum Lookup { case missing, record(Record), unavailable }

    private func query(_ binding: DuelPilotWire.Binding) -> [String: Any]? {
        // A previously stored key for this physical installation/owner is
        // never silently replaced when any generation or app binding changes.
        guard binding.valid, let config = FirebaseProjectConfig.bundled,
              config.matchesApprovedProject, config.googleAppId == binding.appID,
              let parts = try? JSONEncoder().encode([binding.profileID, binding.uid, binding.installID]) else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: DuelPilotWire.sha256(parts)
        ]
    }
    private func lookup(_ binding: DuelPilotWire.Binding) -> Lookup {
        guard var q = query(binding) else { return .unavailable }
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let bytes = value as? Data, bytes.count <= 4096,
              let record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.version == 2, record.binding == binding,
              !record.opaqueKey.isEmpty, DuelPilotWire.publicKey(record.publicDER) != nil else {
            return .unavailable
        }
        return .record(record)
    }

    /// Call only for a separately trusted NEW provisional registration with a
    /// new exact ownership witness. Never use this as load-or-create recovery
    /// for a previous registration, incomplete record or lost key.
    func createForNewProvisionalBinding(_ binding: DuelPilotWire.Binding,
                                        current: @Sendable () -> Bool) -> Data? {
        guard current(), SecureEnclave.isAvailable, case .missing = lookup(binding),
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                           .privateKeyUsage, nil),
              let privateKey = try? SecureEnclave.P256.Signing.PrivateKey(accessControl: access),
              let q = query(binding), current() else { return nil }
        let publicDER = privateKey.publicKey.derRepresentation
        guard DuelPilotWire.publicKey(publicDER) != nil else { return nil }
        let record = Record(version: 2, binding: binding, opaqueKey: privateKey.dataRepresentation, publicDER: publicDER)
        guard let encoded = try? JSONEncoder().encode(record), encoded.count <= 4096, current() else { return nil }
        var add = q
        add[kSecValueData as String] = encoded
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // Add only. A conflicting record, failed save or uncertain ACK never
        // deletes, updates or rotates a preexisting key.
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess,
              case .record(let observed) = lookup(binding),
              observed.opaqueKey == record.opaqueKey, observed.publicDER == publicDER, current() else { return nil }
        return publicDER
    }

    func publicDERForExistingBinding(_ binding: DuelPilotWire.Binding,
                                     current: @Sendable () -> Bool) -> Data? {
        guard current(), SecureEnclave.isAvailable,
              case .record(let record) = lookup(binding),
              let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: record.opaqueKey),
              key.publicKey.derRepresentation == record.publicDER, current() else { return nil }
        return record.publicDER
    }

    /// Never sign a generic caller message. First construct the exact approved
    /// challenge transcript tied to the mount key and current provisional owner.
    func signExistingChallenge(_ challengeJSON: Data, binding: DuelPilotWire.Binding,
                               current: @Sendable () -> Bool) -> DuelPilotWire.Proof? {
        guard current(), SecureEnclave.isAvailable,
              case .record(let record) = lookup(binding),
              let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: record.opaqueKey),
              key.publicKey.derRepresentation == record.publicDER,
              let message = DuelPilotWire.challengeBytes(challengeJSON, binding: binding, mountPublicDER: record.publicDER),
              current(), let sig = try? key.signature(for: message), current(),
              let proof = DuelPilotWire.proof(challengeJSON: challengeJSON, binding: binding,
                                              publicDER: record.publicDER, signatureDER: sig.derRepresentation),
              current() else { return nil }
        return proof
    }
}
