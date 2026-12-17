import Foundation

/// Shares SettingsStore's defaults and serializes local read/check/write operations.
@MainActor
final class TodayLearningSlotStore {
    enum CommitWriteResult: Equatable, Sendable {
        case written
        case failed
        case cancelled
    }

    /// Injectable synchronous atomic commit hook for fault testing.
    typealias CommitHook = @MainActor (
        _ storageKey: String,
        _ data: Data,
        _ performAtomicWrite: () -> Void
    ) -> CommitWriteResult

    /// Injectable callback-based commit hook for duplicate-callback and cancellation tests.
    typealias AsyncCommitHook = @MainActor (
        _ storageKey: String,
        _ data: Data,
        _ performAtomicWrite: @escaping @MainActor () -> Void,
        _ finish: @escaping @MainActor (CommitWriteResult) -> Void
    ) -> Void

    private struct Record: Codable {
        let version: Int
        let slot: TodayLearningSlot
    }

    private struct FirstResponseRecord: Codable, Equatable {
        let version: Int
        let scope: TodayFirstResponseScope
        let firstAttempt: TodayFirstAttempt
    }

    private enum PreparedCommit {
        case ready(
            storageKey: String,
            capturedToken: ProfileActivationToken,
            attempt: TodayFirstAttempt,
            encodedData: Data
        )
        case failure(TodayFirstAttemptCommitFailure)
    }

    private let defaults: UserDefaults
    private let currentTokenProvider: @MainActor () -> ProfileActivationToken?
    private let isTokenLiveCheck: @MainActor (ProfileActivationToken) -> Bool
    private let commitHook: CommitHook?
    private var inFlightFirstResponseKeys: Set<String> = []

    init(
        defaults: UserDefaults,
        currentToken: @escaping @MainActor () -> ProfileActivationToken?,
        isTokenLive: @escaping @MainActor (ProfileActivationToken) -> Bool,
        commitHook: CommitHook? = nil
    ) {
        self.defaults = defaults
        self.currentTokenProvider = currentToken
        self.isTokenLiveCheck = isTokenLive
        self.commitHook = commitHook
    }

    convenience init(defaults: UserDefaults, activeProfileID: @escaping @MainActor () -> String) {
        let fallbackStoreID = UUID()
        self.init(
            defaults: defaults,
            currentToken: {
                let profileID = activeProfileID()
                guard !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return ProfileActivationToken(storeInstanceID: fallbackStoreID, profileID: profileID, generation: 1)
            },
            isTokenLive: { token in
                token.storeInstanceID == fallbackStoreID
                    && token.generation == 1
                    && token.profileID.utf8.elementsEqual(activeProfileID().utf8)
            }
        )
    }

    private func prefix(for profileID: String) -> String {
        "today_learning_slot." + Data(profileID.utf8).base64EncodedString() + "."
    }

    private func firstResponsePrefix(for profileID: String) -> String {
        "today_first_response." + Data(profileID.utf8).base64EncodedString() + "."
    }

    func removeSlots(forDeletedProfile profileID: String) {
        let slotScope = prefix(for: profileID)
        let firstScope = firstResponsePrefix(for: profileID)
        for name in defaults.dictionaryRepresentation().keys
        where name.hasPrefix(slotScope) || name.hasPrefix(firstScope) {
            defaults.removeObject(forKey: name)
        }
    }

    // Base64 components cannot contain the separator. Keep the key stable across versions.
    private func storageKey(_ key: TodayLearningSlot.Key) -> String? {
        let parts = [key.profileID, key.fixtureID]
        guard parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              let token = currentTokenProvider(),
              token.profileID.utf8.elementsEqual(key.profileID.utf8),
              isTokenLiveCheck(token) else {
            return nil
        }
        return prefix(for: key.profileID) + Data(key.fixtureID.utf8).base64EncodedString()
    }

    private func firstResponseStorageKey(for scope: TodayFirstResponseScope) -> String? {
        guard scope.isWellFormed else { return nil }
        return firstResponsePrefix(for: scope.profileID)
            + Data(scope.candidateID.utf8).base64EncodedString()
            + "."
            + Data(scope.revision.utf8).base64EncodedString()
    }

    private func decode(_ value: Any, for name: String) -> TodayLearningSlot? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == 1, storageKey(record.slot.key) == name,
              record.slot.isConsistent else { return nil }
        return record.slot
    }

    private func decodeFirstResponse(_ value: Any, for scope: TodayFirstResponseScope) -> FirstResponseRecord? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(FirstResponseRecord.self, from: data),
              record.version == 1,
              record.scope == scope,
              record.scope.isWellFormed,
              record.firstAttempt.isValid else {
            return nil
        }
        return record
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

    // MARK: - LU-03 Durable First Response & Commit-Before-Reveal Barrier

    /// Restores an immutable first attempt scoped by `(profileID, candidateID, revision)`.
    /// Fails closed on stale tokens, ineligible profiles, or corrupt stored records.
    func loadFirstAttempt(
        for scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> TodayFirstAttemptLoadState {
        guard isAuthorized(scope: scope, token: token, extraAuthorization: extraAuthorization) != nil,
              let key = firstResponseStorageKey(for: scope) else {
            return .unauthorized
        }
        guard let existing = defaults.object(forKey: key) else {
            return .empty
        }
        guard let record = decodeFirstResponse(existing, for: scope) else {
            return .corrupt
        }
        return .committed(record.firstAttempt)
    }

    /// Commits one immutable first response synchronously with pre-write checks, atomic write,
    /// and a post-write authorization recheck before unlocking self-review.
    @discardableResult
    func commitFirstAttempt(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> TodayFirstAttemptCommitOutcome {
        switch prepareCommit(
            text: text,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            now: now
        ) {
        case .failure(let reason):
            return .rejected(reason)
        case .ready(let storageKey, let capturedToken, let attempt, let encodedData):
            inFlightFirstResponseKeys.insert(storageKey)
            defer { inFlightFirstResponseKeys.remove(storageKey) }

            let performAtomicWrite: @MainActor () -> Void = {
                self.defaults.set(encodedData, forKey: storageKey)
            }
            let writeResult: CommitWriteResult
            if let commitHook {
                writeResult = commitHook(storageKey, encodedData, performAtomicWrite)
            } else {
                performAtomicWrite()
                writeResult = .written
            }

            return finalizePostWrite(
                writeResult: writeResult,
                storageKey: storageKey,
                encodedData: encodedData,
                attempt: attempt,
                capturedToken: capturedToken,
                extraAuthorization: extraAuthorization
            )
        }
    }

    /// Callback-based commit path with duplicate-callback suppression and post-write recheck.
    func commitFirstAttempt(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now,
        asyncHook: AsyncCommitHook,
        completion: @escaping @MainActor (TodayFirstAttemptCommitOutcome) -> Void
    ) {
        switch prepareCommit(
            text: text,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            now: now
        ) {
        case .failure(let reason):
            completion(.rejected(reason))
        case .ready(let storageKey, let capturedToken, let attempt, let encodedData):
            inFlightFirstResponseKeys.insert(storageKey)
            var didFinish = false

            let performAtomicWrite: @MainActor () -> Void = {
                self.defaults.set(encodedData, forKey: storageKey)
            }

            asyncHook(storageKey, encodedData, performAtomicWrite) { writeResult in
                guard !didFinish else {
                    // Fail closed on duplicate completion callbacks: never re-deliver success.
                    return
                }
                didFinish = true
                self.inFlightFirstResponseKeys.remove(storageKey)

                let outcome = self.finalizePostWrite(
                    writeResult: writeResult,
                    storageKey: storageKey,
                    encodedData: encodedData,
                    attempt: attempt,
                    capturedToken: capturedToken,
                    extraAuthorization: extraAuthorization
                )
                completion(outcome)
            }
        }
    }

    private func isAuthorized(
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)?
    ) -> ProfileActivationToken? {
        guard scope.isWellFormed,
              let resolved = token ?? currentTokenProvider(),
              resolved.isWellFormed,
              resolved.profileID.utf8.elementsEqual(scope.profileID.utf8),
              isTokenLiveCheck(resolved),
              extraAuthorization?() ?? true else {
            return nil
        }
        return resolved
    }

    private func prepareCommit(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)?,
        now: Date
    ) -> PreparedCommit {
        guard let capturedToken = isAuthorized(
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization
        ), let storageKey = firstResponseStorageKey(for: scope) else {
            return .failure(.unauthorizedOrStaleToken)
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.blankInput)
        }
        guard text.utf16.count <= TodayLearningSlot.maxResponseUTF16 else {
            return .failure(.overLimit)
        }
        guard !inFlightFirstResponseKeys.contains(storageKey) else {
            return .failure(.duplicateInFlight)
        }

        if let existing = defaults.object(forKey: storageKey) {
            if decodeFirstResponse(existing, for: scope) != nil {
                return .failure(.alreadyCommitted)
            }
            return .failure(.corruptExistingRecord)
        }

        let attempt = TodayFirstAttempt(text: text, submittedAt: now)
        guard attempt.isValid,
              let encodedData = try? JSONEncoder().encode(
                  FirstResponseRecord(version: 1, scope: scope, firstAttempt: attempt)
              ) else {
            return .failure(.writeFailed)
        }

        return .ready(
            storageKey: storageKey,
            capturedToken: capturedToken,
            attempt: attempt,
            encodedData: encodedData
        )
    }

    private func finalizePostWrite(
        writeResult: CommitWriteResult,
        storageKey: String,
        encodedData: Data,
        attempt: TodayFirstAttempt,
        capturedToken: ProfileActivationToken,
        extraAuthorization: (@MainActor () -> Bool)?
    ) -> TodayFirstAttemptCommitOutcome {
        switch writeResult {
        case .failed:
            return .rejected(.writeFailed)
        case .cancelled:
            return .rejected(.writeCancelled)
        case .written:
            guard defaults.data(forKey: storageKey) == encodedData else {
                return .rejected(.writeFailed)
            }
            // Post-write authorization recheck: if the epoch/generation rotated or eligibility
            // was lost during the commit, refuse success while preserving the committed record.
            guard isTokenLiveCheck(capturedToken), extraAuthorization?() ?? true else {
                return .rejected(.postWriteAuthorizationLost)
            }
            return .committed(attempt)
        }
    }
}

private extension TodayLearningSlot {
    var isConsistent: Bool {
        for attempt in [first, probe].compactMap({ $0 }) {
            guard !attempt.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  attempt.response.utf16.count <= TodayLearningSlot.maxResponseUTF16 else {
                return false
            }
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
