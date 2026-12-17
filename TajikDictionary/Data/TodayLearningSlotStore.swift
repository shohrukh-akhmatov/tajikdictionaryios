import Foundation

/// Shares SettingsStore's defaults and serializes local read/check/write operations.
@MainActor
struct TodayLearningSlotStore {
    private struct Record: Codable {
        let version: Int
        let slot: TodayLearningSlot
    }

    private let defaults: UserDefaults
    private let activeProfileID: @MainActor () -> String

    init(defaults: UserDefaults, activeProfileID: @escaping @MainActor () -> String) {
        self.defaults = defaults
        self.activeProfileID = activeProfileID
    }

    private func prefix(for profileID: String) -> String {
        "today_learning_slot." + Data(profileID.utf8).base64EncodedString() + "."
    }

    func removeSlots(forDeletedProfile profileID: String) {
        let scope = prefix(for: profileID)
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(scope) {
            defaults.removeObject(forKey: name)
        }
    }

    // Base64 components cannot contain the separator. Keep the key stable across versions.
    private func storageKey(_ key: TodayLearningSlot.Key) -> String? {
        let parts = [key.profileID, key.fixtureID]
        guard activeProfileID().utf8.elementsEqual(key.profileID.utf8),
              parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        return prefix(for: key.profileID) + Data(key.fixtureID.utf8).base64EncodedString()
    }

    private func decode(_ value: Any, for name: String) -> TodayLearningSlot? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == 1, storageKey(record.slot.key) == name,
              record.slot.isConsistent else { return nil }
        return record.slot
    }

    /// Resume in memory only. Save after handling the action as usual.
    func restore(for key: TodayLearningSlot.Key, now: Date) -> TodayLearningSlot? {
        guard let name = storageKey(key), let value = defaults.object(forKey: name),
              var slot = decode(value, for: name) else { return nil }
        slot.reduce(.resume, for: key, now: now)
        return slot
    }

    /// Refuse unknown formats, corrupt data and stale snapshots without clearing progress.
    func save(_ slot: TodayLearningSlot, for key: TodayLearningSlot.Key) -> Bool {
        guard let name = storageKey(key), storageKey(slot.key) == name,
              slot.isConsistent else { return false }
        if let value = defaults.object(forKey: name) {
            guard let old = decode(value, for: name),
                  old.first == nil || old.first == slot.first,
                  old.review == nil || old.review == slot.review,
                  old.probe == nil || old.probe == slot.probe,
                  !old.probeHelpLogged || slot.probeHelpLogged,
                  old.step == .reading || slot.step != .reading,
                  old.step != .probe || slot.step == .probe else { return false }
        }
        guard let data = try? JSONEncoder().encode(Record(version: 1, slot: slot)) else { return false }
        defaults.set(data, forKey: name)
        return true
    }
}

private extension TodayLearningSlot {
    var isConsistent: Bool {
        for attempt in [first, probe].compactMap({ $0 }) {
            guard !attempt.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        guard review == nil || first != nil,
              !probeHelpLogged || probe != nil,
              step == .probe || (probe == nil && probeDraft.isEmpty),
              step == .reading || (answers.count == 3 && mode == .text) else { return false }
        switch step {
        case .reading: return first == nil && draft.isEmpty
        case .writing: return true
        case .probe: return review != nil && (probe == nil || probe?.response == probeDraft)
        }
    }
}
