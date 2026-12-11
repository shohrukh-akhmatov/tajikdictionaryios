import AVFoundation
import Foundation
import Observation
import Speech

/// One-shot on-device-friendly speech transcriber used for Voice Search and the spoken
/// pronunciation check. Always optional: if permission or recognition is unavailable the
/// caller simply gets `.unavailable` and the typed experience keeps working.
@MainActor
@Observable
final class VoiceRecognizer {
    enum State: Equatable {
        case idle
        case listening
        case unavailable(String)
    }

    private(set) var state: State = .idle
    private(set) var transcript: String = ""

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTask: Task<Void, Never>?
    private var onFinish: ((String) -> Void)?

    var isListening: Bool { state == .listening }

    nonisolated static func isLocaleSupported(_ localeIdentifier: String?) -> Bool {
        guard let id = localeIdentifier, !id.isEmpty else { return false }
        let normalized = id.replacingOccurrences(of: "_", with: "-").lowercased()
        return SFSpeechRecognizer.supportedLocales().contains {
            $0.identifier.replacingOccurrences(of: "_", with: "-").lowercased() == normalized
        }
    }

    /// Starts listening. `localeIdentifier` of nil falls back to the device locale (Tajik has no
    /// Apple speech model, so callers pass `ru-RU` / `en-US` / `uz-UZ` where supported).
    func start(localeIdentifier: String?, onFinish: @escaping (String) -> Void) async {
        guard state != .listening else { return }
        self.onFinish = onFinish
        transcript = ""

        guard await Self.requestSpeechAuthorization() else {
            state = .unavailable("Speech recognition permission was not granted.")
            return
        }
        guard await Self.requestMicrophoneAuthorization() else {
            state = .unavailable("Microphone permission was not granted.")
            return
        }

        let locale = localeIdentifier.map(Locale.init(identifier:)) ?? Locale.current
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            state = .unavailable("Speech recognition is not available for this language.")
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            self.request = request

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            state = .listening

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let text, !text.isEmpty {
                        self.transcript = text
                        self.armSilenceTimer()
                    }
                    if isFinal || failed {
                        self.finish()
                    }
                }
            }
            armSilenceTimer(seconds: 6)
        } catch {
            teardown()
            state = .unavailable("Could not start the microphone.")
        }
    }

    /// Ends listening and delivers the best transcript so far.
    func stop() {
        finish()
    }

    private func armSilenceTimer(seconds: Double = 1.6) {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func finish() {
        guard state == .listening else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        teardown()
        state = .idle
        let callback = onFinish
        onFinish = nil
        if !text.isEmpty { callback?(text) }
    }

    private func teardown() {
        silenceTask?.cancel()
        silenceTask = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Permissions

    private static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private static func requestMicrophoneAuthorization() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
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
