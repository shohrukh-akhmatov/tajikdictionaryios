import AVFoundation
import Foundation
import Observation
import Speech

/// Unique attempt identity is reserved synchronously, before any permission
/// suspension. Revoking an old token never retires a newer attempt.
struct VoiceRecognitionGeneration {
    private(set) var current: UUID?
    private(set) var draining: UUID?
    private(set) var actionEpoch = UUID()

    mutating func begin(renderedEpoch: UUID) -> UUID? {
        guard actionEpoch == renderedEpoch else { return nil }
        actionEpoch = UUID()
        guard current == nil, draining == nil else { return nil }
        let id = UUID()
        current = id
        draining = id
        return id
    }

    func owns(_ id: UUID) -> Bool { current == id }

    @discardableResult
    mutating func finishPermission(_ id: UUID) -> Bool {
        guard draining == id else { return false }
        draining = nil
        return true
    }

    @discardableResult
    mutating func retire(_ id: UUID) -> Bool {
        guard owns(id) else { return false }
        current = nil
        actionEpoch = UUID()
        return true
    }
}

/// One-shot local-only speech transcription for optional Voice Search.
/// Unsupported or denied recognition always leaves typed search available.
@MainActor
@Observable
final class VoiceRecognizer {
    enum State: Equatable {
        case idle
        case requesting
        case listening
        case unavailable(String)
    }

    private(set) var state: State = .idle
    private(set) var transcript: String = ""
    private var generation = VoiceRecognitionGeneration()

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var permissionTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var onFinish: ((String) -> Void)?
    private var isCurrentRoute: (() -> Bool)?
    private var installedTap = false
    private var hardwareAttempt: UUID?
    private static var activeHardwareAttempt: UUID?
    private static var activePermissionAttempt: UUID?

    var isListening: Bool { state == .listening }
    var currentAttempt: UUID? { generation.current }
    var actionEpoch: UUID { generation.actionEpoch }
    var isPermissionDraining: Bool { generation.draining != nil }

    nonisolated private static func normalizedLocale(_ id: String) -> String {
        id.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    nonisolated static func isLocaleSupported(_ localeIdentifier: String?) -> Bool {
        guard let id = localeIdentifier, !id.isEmpty else { return false }
        let normalized = normalizedLocale(id)
        return SFSpeechRecognizer.supportedLocales().contains {
            normalizedLocale($0.identifier) == normalized
        }
    }

    private static func localRecognizer(_ id: String) -> SFSpeechRecognizer? {
        guard isLocaleSupported(id),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: id)),
              normalizedLocale(recognizer.locale.identifier) == normalizedLocale(id),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return nil }
        return recognizer
    }

    static func isLocalRecognitionAvailable(_ id: String) -> Bool {
        localRecognizer(id) != nil
    }

    /// Explicit current route only. No nil/device-locale fallback and no
    /// remote recognition fallback. Returns immediately with a reserved token.
    @discardableResult
    func start(localeIdentifier: String, renderedEpoch: UUID, isCurrent: @escaping () -> Bool,
               onFinish: @escaping (String) -> Void) -> UUID? {
        guard let attempt = generation.begin(renderedEpoch: renderedEpoch) else { return nil }
        guard isCurrent(), Self.activePermissionAttempt == nil, Self.activeHardwareAttempt == nil,
              Self.localRecognizer(localeIdentifier) != nil else {
            // Nothing was submitted to the OS. Release only this unstarted
            // reservation. Its rendered action has nonetheless been consumed.
            generation.retire(attempt)
            generation.finishPermission(attempt)
            state = .unavailable(AppLanguage.localized("Speech recognition is unavailable."))
            return nil
        }
        Self.activePermissionAttempt = attempt
        self.onFinish = onFinish
        isCurrentRoute = isCurrent
        transcript = ""
        state = .requesting
        permissionTask = Task { [weak self] in
            guard let self else {
                // The task may begin after the old view/recognizer was released.
                // Only this exact abandoned reservation can be cleared.
                if Self.activePermissionAttempt == attempt { Self.activePermissionAttempt = nil }
                return
            }
            await self.startReserved(attempt, localeIdentifier: localeIdentifier)
        }
        return attempt
    }

    private func authorized(_ attempt: UUID) -> Bool {
        generation.owns(attempt) && (isCurrentRoute?() ?? false)
    }

    private func startReserved(_ attempt: UUID, localeIdentifier: String) async {
        // Permission continuations are not cancellable platform operations.
        // A retired attempt drains before another permission request may begin.
        defer {
            if generation.finishPermission(attempt) {
                permissionTask = nil
                if Self.activePermissionAttempt == attempt { Self.activePermissionAttempt = nil }
            }
        }
        guard !Task.isCancelled, authorized(attempt),
              Self.localRecognizer(localeIdentifier) != nil else {
            cancel(attempt); return
        }
        let speechAllowed = await Self.requestSpeechAuthorization()
        guard !Task.isCancelled, authorized(attempt) else { cancel(attempt); return }
        guard speechAllowed else {
            fail(attempt, AppLanguage.localized("Speech recognition permission was not granted.")); return
        }
        let micAllowed = await Self.requestMicrophoneAuthorization()
        guard !Task.isCancelled, authorized(attempt) else { cancel(attempt); return }
        guard micAllowed else {
            fail(attempt, AppLanguage.localized("Microphone permission was not granted.")); return
        }
        guard let recognizer = Self.localRecognizer(localeIdentifier),
              Self.activeHardwareAttempt == nil, authorized(attempt) else {
            fail(attempt, AppLanguage.localized("Speech recognition is not available for this language.")); return
        }

        // No suspension from the final route/local capability check into
        // microphone setup. Hardware ownership is specific to this attempt.
        Self.activeHardwareAttempt = attempt
        hardwareAttempt = attempt
        self.recognizer = recognizer
        do {
            let sessionError: Error? = await withCheckedContinuation { continuation in
                AudioSessionCoordinator.shared.activate(
                    category: .record,
                    mode: .measurement,
                    options: .duckOthers
                ) { error in
                    continuation.resume(returning: error)
                }
            }
            if let sessionError { throw sessionError }
            guard !Task.isCancelled, authorized(attempt), hardwareAttempt == attempt else {
                cancel(attempt); return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true
            self.request = request

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0,
                  authorized(attempt), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
                cancel(attempt); return
            }
            Self.installAudioTap(on: input, format: format, request: request)
            installedTap = true
            audioEngine.prepare()
            try audioEngine.start()
            state = .listening

            task = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, failed in
                Task { @MainActor [weak self] in
                    guard let self, self.generation.owns(attempt) else { return }
                    guard self.authorized(attempt), self.hardwareAttempt == attempt,
                          self.state == .listening else { self.cancel(attempt); return }
                    if failed {
                        self.fail(attempt, AppLanguage.localized("Speech recognition is unavailable."))
                        return
                    }
                    if let text, !text.isEmpty {
                        self.transcript = text
                        self.armSilenceTimer(attempt)
                    }
                    if isFinal { self.finish(attempt) }
                }
            }
            armSilenceTimer(attempt, seconds: 6)
        } catch {
            fail(attempt, AppLanguage.localized("Could not start the microphone."))
        }
    }

    /// Explicit stop delivers only the exact current authorized attempt.
    /// Stopping while permission is pending is cancellation, not transcription.
    func stop(_ attempt: UUID) {
        guard generation.owns(attempt) else { return }
        if state == .listening { finish(attempt) } else { cancel(attempt) }
    }

    func cancel(_ attempt: UUID) {
        retire(attempt, next: .idle)
    }

    private func fail(_ attempt: UUID, _ message: String) {
        retire(attempt, next: authorized(attempt) ? .unavailable(message) : .idle)
    }

    private func armSilenceTimer(_ attempt: UUID, seconds: Double = 1.6) {
        guard authorized(attempt) else { cancel(attempt); return }
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(attempt)
        }
    }

    private func finish(_ attempt: UUID) {
        guard generation.owns(attempt) else { return }
        guard state == .listening, authorized(attempt) else { cancel(attempt); return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinish
        let route = isCurrentRoute
        retire(attempt, next: .idle)
        if !text.isEmpty, route?() == true { callback?(text) }
    }

    private func retire(_ attempt: UUID, next: State) {
        guard generation.retire(attempt) else { return }
        if generation.draining == attempt { permissionTask?.cancel() }
        silenceTask?.cancel()
        silenceTask = nil
        onFinish = nil
        isCurrentRoute = nil
        transcript = ""
        teardown(attempt)
        state = next
    }

    private func teardown(_ attempt: UUID) {
        guard hardwareAttempt == attempt else { return }
        if audioEngine.isRunning { audioEngine.stop() }
        if installedTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            installedTap = false
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        recognizer = nil
        hardwareAttempt = nil
        if Self.activeHardwareAttempt == attempt {
            Self.activeHardwareAttempt = nil
            AudioSessionCoordinator.shared.deactivate(options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Nonisolated OS callback registration

    nonisolated private static func installAudioTap(
        on input: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, Bool, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onUpdate(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                error != nil
            )
        }
    }

    // MARK: - Permissions

    nonisolated private static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private static func requestMicrophoneAuthorization() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // MARK: - Pronunciation scoring

    /// Loose similarity (0...1) between what the learner said and the target word, used for a
    /// forgiving pronunciation check (accent- and case-insensitive; Levenshtein-based).
    static func similarity(spoken: String, target: String) -> Double {
        let a = normalize(spoken)
        let b = normalize(target)
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b || a.contains(b) { return 1 }
        let distance = levenshtein(Array(a), Array(b))
        let longest = max(a.count, b.count)
        return max(0, 1 - Double(distance) / Double(longest))
    }

    private static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.letters.inverted)
            .joined()
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
