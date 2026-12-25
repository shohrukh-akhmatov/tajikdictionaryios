import AVFoundation
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

struct MinimalPairItem: Identifiable {
    let id: String
    let wordA: String
    let ipaA: String
    let wordB: String
    let ipaB: String
    let contrastNote: String
}

struct EarQuestionScope: Equatable {
    let mountedVisit: UUID
    let question: UUID
    let pairID: String
    let targetIsA: Bool
    let owner: WordGameLaunchOrigin

    /// Mint only at stable lab/selection/foreground boundaries. Repeated
    /// notifications or a change in the conditional content keep the visit.
    static func reconciledVisit(_ existing: UUID?, owner: WordGameLaunchOrigin?,
                                observed: WordGameLaunchOrigin?, mounted: Bool,
                                foreground: Bool, earSelected: Bool) -> UUID? {
        guard mounted, foreground, earSelected, let owner, observed == owner else { return nil }
        return existing ?? UUID()
    }

    static func admit(visit: UUID?, question: UUID, pairID: String, targetIsA: Bool,
                      owner: WordGameLaunchOrigin?, observed: WordGameLaunchOrigin?,
                      mounted: Bool, foreground: Bool, earSelected: Bool) -> Self? {
        guard mounted, foreground, earSelected, let visit, let owner, observed == owner else { return nil }
        return .init(mountedVisit: visit, question: question, pairID: pairID,
                     targetIsA: targetIsA, owner: owner)
    }
}

private enum PronunciationLabFailure {
    case microphonePermission, microphoneStart, audioUnavailable

    // Fixed, app-localized failure messages only. Do not put NSError text,
    // recording paths, asset filenames or media metadata into visible state.
    var message: String {
        switch self {
        case .microphonePermission: return AppLanguage.localized("Microphone permission was not granted.")
        case .microphoneStart: return AppLanguage.localized("Could not start the microphone.")
        case .audioUnavailable: return AppLanguage.localized("Listening audio unavailable")
        }
    }
}

struct PronunciationLabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(SettingsStore.self) private var settings

    @State private var selectedTab = 0 // 0 = Minimal Pairs, 1 = Ear Trainer, 2 = 4s Shadowing
    @State private var slowSpeed = false
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    // Ear trainer state
    @State private var earIndex = 0
    @State private var earTargetIsA = true
    @State private var earMountedVisit: UUID?
    @State private var earQuestionReceipt = UUID()
    @State private var earOrigin: WordGameLaunchOrigin?
    @State private var didLatchEarOrigin = false
    @State private var earFeedback: (isCorrect: Bool, expected: String, ipa: String?)?
    @State private var earWriteOutcome: SettingsStore.ErrorEventWriteOutcome?
    @State private var earScore = 0
    @State private var earAttempts = 0

    // Shadowing state
    @State private var clipIndex = 0
    @State private var labIsMounted = false
    @State private var shadowVisitID: UUID?
    @State private var shadowMic = ShadowMicOwnership()
    @State private var recordingGate = ShadowHardwareStartGate()
    @State private var playbackGate = ShadowHardwareStartGate()
    @State private var recorder: AVAudioRecorder?
    @State private var pendingRecordingURL: URL?
    @State private var finalizingClipURL: URL?
    @State private var playbackRequestID: UUID?
    @State private var wordPlaybackID = UUID()
    @State private var recorderTimeout: Task<Void, Never>?
    @State private var ownedClip: ShadowOwnedClip?
    @State private var playbackPlayer: AVAudioPlayer?
    @State private var micStatusFailure: PronunciationLabFailure?

    private let minimalPairs: [MinimalPairItem] = [
        MinimalPairItem(id: "mp_short_long_i", wordA: "ship", ipaA: "/ʃɪp/", wordB: "sheep", ipaB: "/ʃiːp/", contrastNote: "Short relaxed /ɪ/ vs tense long /iː/. Keep 'ship' brief and open."),
        MinimalPairItem(id: "mp_theta_s", wordA: "think", ipaA: "/θɪŋk/", wordB: "sink", ipaB: "/sɪŋk/", contrastNote: "Place tongue tip gently between teeth for /θ/; keep behind teeth for /s/."),
        MinimalPairItem(id: "mp_eth_z", wordA: "they", ipaA: "/ðeɪ/", wordB: "zoo", ipaB: "/zuː/", contrastNote: "Voiced dental /ð/ touches upper teeth; /z/ hisses behind the ridge."),
        MinimalPairItem(id: "mp_ae_e", wordA: "pan", ipaA: "/pæn/", wordB: "pen", ipaB: "/pen/", contrastNote: "Drop jaw lower and wider for /æ/ in 'pan' than for mid /e/ in 'pen'."),
        MinimalPairItem(id: "mp_w_v", wordA: "wine", ipaA: "/waɪn/", wordB: "vine", ipaB: "/vaɪn/", contrastNote: "Round lips for /w/ without touching teeth; touch upper teeth to lower lip for /v/."),
        MinimalPairItem(id: "mp_ng_nk", wordA: "sing", ipaA: "/sɪŋ/", wordB: "sink", ipaB: "/sɪŋk/", contrastNote: "Release a pure nasal /ŋ/ in 'sing' without adding a final /k/ or /g/ burst."),
        MinimalPairItem(id: "mp_p_b", wordA: "pat", ipaA: "/pæt/", wordB: "bat", ipaB: "/bæt/", contrastNote: "Release a strong puff of air for initial /p/ vs voiced /b/."),
        MinimalPairItem(id: "mp_r_l", wordA: "right", ipaA: "/raɪt/", wordB: "light", ipaB: "/laɪt/", contrastNote: "Curl tongue slightly back without touching roof for /r/; press tip to ridge for /l/."),
    ]

    private var shadowingClips: [(text: String, asset: String)] {
        let entries = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true)
        if !entries.isEmpty { return entries }
        return [(text: "practice makes perfect when learning a new language.", asset: "en_sentence_2.mp3")]
    }

    private var currentShadowScope: ShadowMicScope? {
        guard labIsMounted, scenePhase == .active, UIApplication.shared.applicationState == .active, selectedTab == 2, let shadowVisitID else { return nil }
        return ShadowMicScope(
            visit: shadowVisitID,
            profileReceipt: settings.practiceSessionID,
            savedRoutesReceipt: settings.savedWordActivation,
            clip: clipIndex
        )
    }

    private var isRecording: Bool { shadowMic.activeTake != nil }

    private var hasRecordedClip: Bool {
        guard let ownedClip, ownedClip.scope == currentShadowScope else { return false }
        return !isRecording && finalizingClipURL == nil && FileManager.default.fileExists(atPath: ownedClip.url.path)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(AppLanguage.localized("Mode"), selection: Binding(get: { selectedTab }, set: selectLabTab)) {
                    Text(AppLanguage.localized("Minimal Pairs")).tag(0)
                    Text(AppLanguage.localized("Ear Trainer")).tag(1)
                    Text(AppLanguage.localized("4s Shadowing")).tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                Toggle(AppLanguage.localized("Slow Playback (0.75×)"), isOn: $slowSpeed)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    .onChange(of: slowSpeed) { _, isSlow in
                        audioPlayer.setRate(isSlow ? 0.75 : 1.0)
                    }

                ScrollView {
                    VStack(spacing: 16) {
                        if selectedTab == 0 {
                            minimalPairsView
                        } else if selectedTab == 1 {
                            earTrainerView
                        } else {
                            shadowingView
                        }
                    }
                    .padding()
                }
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Pronunciation Lab"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) {
                        stopAllAudio()
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !labIsMounted else { return }
                labIsMounted = true
                if !didLatchEarOrigin {
                    didLatchEarOrigin = true
                    earOrigin = observedEarOrigin
                }
                reconcileEarVisit()
                if selectedTab == 2 { shadowVisitID = UUID() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    reconcileEarVisit()
                    if labIsMounted, selectedTab == 2, shadowVisitID == nil {
                        shadowVisitID = UUID()
                    }
                } else {
                    retireForegroundAudio()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retireForegroundAudio()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                reconcileEarVisit()
            }
            .onChange(of: settings.practiceSessionID) { _, _ in
                retireWordAudio()
                reconcileShadowScope()
            }
            .onChange(of: settings.savedWordActivation) { _, _ in
                retireWordAudio()
                reconcileShadowScope()
            }
            .onChange(of: observedEarOrigin) { _, observed in
                guard didLatchEarOrigin, earOrigin != observed else { return }
                // A replaced or unproven owner cannot regain this mounted lab.
                earOrigin = nil
                earMountedVisit = nil
                earQuestionReceipt = UUID()
                earFeedback = nil
                earWriteOutcome = nil
                earScore = 0
                earAttempts = 0
            }
            .onDisappear {
                stopAllAudio()
            }
        }
    }

    private var minimalPairsView: some View {
        VStack(spacing: 14) {
            ForEach(minimalPairs) { item in
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.contrastNote)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)

                        HStack(spacing: 12) {
                            Button {
                                speakWord(item.wordA)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(AppTheme.accent)
                                    Text(item.wordA).font(.headline)
                                    Text(item.ipaA).font(.caption.monospaced()).foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.adaptivePlain)

                            Button {
                                speakWord(item.wordB)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.blue)
                                    Text(item.wordB).font(.headline)
                                    Text(item.ipaB).font(.caption.monospaced()).foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var earTrainerView: some View {
        let pair = minimalPairs[earIndex % minimalPairs.count]
        let renderedQuestion = currentEarQuestion
        // Keep the presentation container stable when optional admission or
        // feedback changes; the lab owns visit creation/retirement, not this
        // conditional child's appearance/disappearance.
        return ZStack {
            if renderedQuestion != nil {
                earTrainerContent(pair: pair, renderedQuestion: renderedQuestion)
            } else {
                ContentUnavailableView(AppLanguage.localized("Saved data unavailable"), systemImage: "ear")
            }
        }
    }

    private func earTrainerContent(pair: MinimalPairItem, renderedQuestion: EarQuestionScope?) -> some View {
        VStack(spacing: 18) {
            AppCard(cornerRadius: 20) {
                VStack(spacing: 14) {
                    Text(AppLanguage.localized("Score: \(earScore) / \(earAttempts)"))
                        .font(.caption.bold())
                        .foregroundStyle(AppTheme.textSecondary)

                    Text(AppLanguage.localized("Which word did you hear?"))
                        .font(.title3.bold())

                    Text(pair.contrastNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .multilineTextAlignment(.center)

                    Button {
                        guard let renderedQuestion, renderedQuestion == currentEarQuestion else { return }
                        playCurrentEarTarget(pair: pair)
                    } label: {
                        Label(AppLanguage.localized("Play Sound"), systemImage: "play.circle.fill")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)

                    HStack(spacing: 12) {
                        Button {
                            guard let renderedQuestion, renderedQuestion == currentEarQuestion,
                                  earFeedback == nil else { return }
                            submitEarChoice(choseA: true, pair: pair, question: renderedQuestion)
                        } label: {
                            VStack {
                                Text(pair.wordA).font(.headline)
                                Text(pair.ipaA).font(.caption.monospaced())
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(earFeedback != nil)

                        Button {
                            guard let renderedQuestion, renderedQuestion == currentEarQuestion,
                                  earFeedback == nil else { return }
                            submitEarChoice(choseA: false, pair: pair, question: renderedQuestion)
                        } label: {
                            VStack {
                                Text(pair.wordB).font(.headline)
                                Text(pair.ipaB).font(.caption.monospaced())
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(earFeedback != nil)
                    }

                    if let earFeedback {
                        let answer = earFeedback.ipa.map { "\(earFeedback.expected) (\($0))" } ?? earFeedback.expected
                        let outcome = earFeedback.isCorrect
                            ? AppLanguage.localized("Correct!") : AppLanguage.localized("Incorrect")
                        let answerMessage = AppLanguage.localized("Answer: \(answer)")
                        Text(verbatim: "\(outcome) \(answerMessage)")
                            .font(.subheadline.bold())
                            .foregroundStyle(earFeedback.isCorrect ? .green : .orange)
                        if let earWriteOutcome, earWriteOutcome != .confirmed {
                            // The exercise answer is valid independently of the
                            // optional diagnostic write. Do not imply it saved.
                            Text(AppLanguage.localized(earWriteOutcome == .unconfirmed
                                ? "Could not confirm saved practice" : "Could not save this practice"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Button(AppLanguage.localized("Next Pair")) {
                            advanceEarPair(expected: renderedQuestion, afterFeedback: true)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    } else {
                        Button(AppLanguage.localized("Skip")) {
                            advanceEarPair(expected: renderedQuestion, afterFeedback: false)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(renderedQuestion == nil)
                    }
                }
                .padding(18)
            }
        }
    }

    private var shadowingView: some View {
        let clip = shadowingClips[clipIndex % shadowingClips.count]
        let shownScope = currentShadowScope
        let shownTakeID = shadowMic.activeTake?.id
        return VStack(spacing: 18) {
            AppCard(cornerRadius: 20) {
                VStack(spacing: 14) {
                    Text(AppLanguage.localized("Clip \(clipIndex + 1) / \(shadowingClips.count)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)

                    Text("\"\(clip.text)\"")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Button {
                            stepShadowClip(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.adaptiveBordered)
                        .accessibilityLabel(Text(AppLanguage.localized("Previous")))

                        Button {
                            guard let shownScope, currentShadowScope == shownScope, !isRecording else { return }
                            stopOwnedPlayback()
                            retireWordAudio()
                            audioPlayer.setRate(slowSpeed ? 0.75 : 1.0)
                            audioPlayer.play(filename: clip.asset, admit: { currentShadowScope == shownScope && !isRecording })
                        } label: {
                            Label(AppLanguage.localized("Listen Native"), systemImage: "play.circle.fill")
                                .font(.headline)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)

                        Button {
                            stepShadowClip(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.adaptiveBordered)
                        .accessibilityLabel(Text(AppLanguage.localized("Next")))
                    }

                    if audioPlayer.loadError != nil {
                        Text(PronunciationLabFailure.audioUnavailable.message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(20)
            }

            VStack(spacing: 12) {
                Text(isRecording ? AppLanguage.localized("Recording 4s shadow clip…") : AppLanguage.localized("Tap to record your voice & compare"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                Button {
                    guard let shownScope, shownScope == currentShadowScope else { return }
                    if let shownTakeID {
                        finishRecording(takeID: shownTakeID)
                    } else {
                        startRecording(expectedScope: shownScope)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(isRecording ? Color.red : AppTheme.accent)
                            .frame(width: 76, height: 76)
                        Image(systemName: isRecording ? "square.fill" : "mic.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                    }
                }

                if hasRecordedClip, let shownURL = ownedClip?.url {
                    Button {
                        playRecordedShadow(expectedURL: shownURL)
                    } label: {
                        Label(AppLanguage.localized("Play Back Your Voice"), systemImage: "waveform")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.adaptiveBordered)
                }

                if let micStatusFailure {
                    Text(micStatusFailure.message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private func speakWord(_ word: String) {
        guard labIsMounted, scenePhase == .active, selectedTab != 2 else { return }
        retireWordAudio()
        let token = wordPlaybackID
        let tab = selectedTab
        let owner = settings.practiceSessionID
        let receipt = settings.savedWordActivation
        let question = currentEarQuestion
        let admit: @MainActor () -> Bool = {
            labIsMounted && scenePhase == .active && UIApplication.shared.applicationState == .active
                && wordPlaybackID == token && selectedTab == tab
                && settings.practiceSessionID == owner && settings.savedWordActivation == receipt
                && currentEarQuestion == question
        }
        let rate: Float = slowSpeed ? 0.75 : 1.0
        let ttsRate: Float = slowSpeed ? 0.35 : settings.avSpeechRate
        audioPlayer.setRate(rate)
        audioPlayer.play(
            filename: "audio/pron_lab/\(word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).mp3",
            admit: admit,
            onFailure: {
                guard admit() else { return }
                SpeechSpeaker.shared.speak(word, localeIdentifier: "en-US", rate: ttsRate,
                                           admit: admit, onSubmission: nil)
            }
        )
    }

    private func retireWordAudio() {
        wordPlaybackID = UUID()
        audioPlayer.stop()
        SpeechSpeaker.shared.stop()
    }

    private func retireForegroundAudio() {
        earMountedVisit = nil
        earQuestionReceipt = UUID()
        shadowVisitID = nil
        clearShadowRecording()
        retireWordAudio()
    }

    private func playCurrentEarTarget(pair: MinimalPairItem) {
        let word = earTargetIsA ? pair.wordA : pair.wordB
        speakWord(word)
    }

    private var observedEarOrigin: WordGameLaunchOrigin? {
        guard let mountedOrigin,
              let proof = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              mountedOrigin.profileID.utf8.elementsEqual(proof.owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(proof.owner) else { return nil }
        return proof
    }

    private func reconcileEarVisit() {
        earMountedVisit = EarQuestionScope.reconciledVisit(earMountedVisit,
            owner: earOrigin, observed: observedEarOrigin, mounted: labIsMounted,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
            earSelected: selectedTab == 1)
    }

    private var currentEarQuestion: EarQuestionScope? {
        guard selectedTab == 1, labIsMounted, earMountedVisit != nil,
              scenePhase == .active, UIApplication.shared.applicationState == .active else { return nil }
        return EarQuestionScope.admit(visit: earMountedVisit, question: earQuestionReceipt,
            pairID: minimalPairs[earIndex % minimalPairs.count].id, targetIsA: earTargetIsA,
            owner: earOrigin, observed: observedEarOrigin, mounted: labIsMounted,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
            earSelected: selectedTab == 1)
    }

    private func advanceEarPair(expected: EarQuestionScope?, afterFeedback: Bool) {
        guard let expected, currentEarQuestion == expected,
              (earFeedback != nil) == afterFeedback else { return }
        retireWordAudio()
        earQuestionReceipt = UUID()
        earIndex = (earIndex + 1) % minimalPairs.count
        earTargetIsA = Bool.random()
        earFeedback = nil
        earWriteOutcome = nil
        if afterFeedback {
            playCurrentEarTarget(pair: minimalPairs[earIndex])
        }
    }

    private func submitEarChoice(choseA: Bool, pair: MinimalPairItem, question: EarQuestionScope) {
        guard currentEarQuestion == question, earFeedback == nil, pair.id == question.pairID else { return }
        let expected = question.targetIsA ? pair.wordA : pair.wordB
        let actual = choseA ? pair.wordA : pair.wordB
        let ok = choseA == question.targetIsA
        let outcome: SettingsStore.ErrorEventWriteOutcome? = ok ? nil : settings.recordErrorEvent(
            context: modelContext, category: "pronunciation:\(pair.id)", source: "pronunciation_lab",
            itemId: pair.id, sessionId: "ear_trainer", expectedText: expected, actualText: actual,
            authorize: { currentEarQuestion == question && earFeedback == nil }
        )
        guard currentEarQuestion == question, earFeedback == nil else { return }
        earAttempts += 1
        earWriteOutcome = outcome
        if ok {
            earScore += 1
            earFeedback = (true, expected, nil)
        } else {
            earFeedback = (false, expected, question.targetIsA ? pair.ipaA : pair.ipaB)
        }
    }

    private func selectLabTab(_ tab: Int) {
        guard tab != selectedTab else { return }
        retireWordAudio()
        if selectedTab == 2 {
            shadowVisitID = nil
            clearShadowRecording()
        }
        selectedTab = tab
        reconcileEarVisit()
        if tab == 2 && labIsMounted { shadowVisitID = UUID() }
    }

    private func stepShadowClip(by delta: Int) {
        guard currentShadowScope != nil else { return }
        let count = shadowingClips.count
        let next = (clipIndex + delta + count) % count
        guard next != clipIndex else { return }
        // Returning to the same clip index is a different recording visit.
        shadowVisitID = UUID()
        retireWordAudio()
        clearShadowRecording()
        clipIndex = next
    }

    private func startRecording(expectedScope: ShadowMicScope) {
        guard let request = shadowMic.beginPermission(
            expectedScope: expectedScope, currentScope: currentShadowScope
        ) else { return }
        micStatusFailure = nil
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                self.completeShadowPermission(request, granted: granted)
            }
        }
    }

    @MainActor
    private func completeShadowPermission(_ request: ShadowMicRequest, granted: Bool) {
        switch shadowMic.resolvePermission(request, currentScope: currentShadowScope, granted: granted) {
        case .ignored:
            return
        case .denied:
            micStatusFailure = .microphonePermission
        case .record(let take):
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("zabonomuz_shadow_clip-\(take.id.uuidString).m4a")
            retireWordAudio()
            stopOwnedPlayback()
            let gate = recordingGate
            gate.arm(take.id)
            fenceOwnerChange(gate: gate, id: take.id)
            pendingRecordingURL = url
            AudioSessionCoordinator.shared.activate(
                category: .playAndRecord, mode: .default, options: [.defaultToSpeaker]
            ) { error in
                guard shadowMic.activeTake?.id == take.id, take.scope == currentShadowScope,
                      pendingRecordingURL == url, gate.permits(take.id) else {
                    return
                }
                if error != nil {
                    failRecording(take: take, url: url)
                    return
                }
                let settingsBox = PronunciationSendableBox<[String: Any]>(value: [
                    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                    AVSampleRateKey: 16000,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
                ])
                AudioSessionCoordinator.shared.performPlaybackWork {
                    guard gate.permits(take.id) else { return }
                    let result: Result<PronunciationSendableBox<AVAudioRecorder>, NSError>
                    do {
                        let rec = try AVAudioRecorder(url: url, settings: settingsBox.value)
                        guard rec.prepareToRecord() else {
                            rec.stop()
                            throw NSError(domain: "PronunciationLab", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: "Could not prepare recording."])
                        }
                        result = .success(PronunciationSendableBox(value: rec))
                    } catch {
                        try? FileManager.default.removeItem(at: url)
                        result = .failure(error as NSError)
                    }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard shadowMic.activeTake?.id == take.id, take.scope == currentShadowScope,
                                  pendingRecordingURL == url, gate.permits(take.id) else {
                                if case .success(let box) = result {
                                    AudioSessionCoordinator.shared.performPlaybackWork {
                                        box.value.stop()
                                        try? FileManager.default.removeItem(at: url)
                                    }
                                }
                                return
                            }
                            switch result {
                            case .failure:
                                failRecording(take: take, url: url)
                            case .success(let box):
                                // Store the exact prepared recorder before queuing its one-shot start.
                                // Retirement can now synchronously revoke and queue its stop.
                                recorder = box.value
                                AudioSessionCoordinator.shared.performPlaybackWork {
                                    let started = gate.startOnce(take.id) { box.value.record(forDuration: 4.0) }
                                    DispatchQueue.main.async {
                                        MainActor.assumeIsolated {
                                            guard shadowMic.activeTake?.id == take.id,
                                                  take.scope == currentShadowScope,
                                                  pendingRecordingURL == url, gate.permits(take.id) else { return }
                                            guard started == true else {
                                                failRecording(take: take, url: url)
                                                return
                                            }
                                            pendingRecordingURL = nil
                                            releaseOwnedClip()
                                            ownedClip = ShadowOwnedClip(scope: take.scope, url: url)
                                            recorderTimeout?.cancel()
                                            recorderTimeout = Task { @MainActor in
                                                do { try await Task.sleep(for: .seconds(4.1)) }
                                                catch { return }
                                                guard !Task.isCancelled else { return }
                                                finishRecording(takeID: take.id)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func failRecording(take: ShadowMicTake, url: URL) {
        guard shadowMic.activeTake?.id == take.id, pendingRecordingURL == url else { return }
        finishRecording(takeID: take.id)
        micStatusFailure = .microphoneStart
    }

    private func finishRecording(takeID: UUID) {
        guard let finished = shadowMic.finishTake(takeID) else { return }
        recordingGate.revoke(takeID)
        recorderTimeout?.cancel()
        recorderTimeout = nil
        let activeRecorder = recorder.map { PronunciationSendableBox(value: $0) }
        recorder = nil
        let abandonedURL = pendingRecordingURL
        pendingRecordingURL = nil
        let clipURL = abandonedURL == nil ? ownedClip?.url : nil
        finalizingClipURL = clipURL
        AudioSessionCoordinator.shared.performPlaybackWork {
            activeRecorder?.value.stop()
            if activeRecorder != nil, let abandonedURL { try? FileManager.default.removeItem(at: abandonedURL) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if finalizingClipURL == clipURL { finalizingClipURL = nil }
                }
            }
        }
        if finished.scope != currentShadowScope { releaseOwnedClip() }
    }

    // Observable receipts change on the main actor. Revoke the exact native start
    // authorization in willSet, before a deferred SwiftUI onChange can retire UI state.
    private func fenceOwnerChange(gate: ShadowHardwareStartGate, id: UUID) {
        withObservationTracking {
            _ = settings.practiceSessionID
            _ = settings.savedWordActivation
        } onChange: {
            gate.revoke(id)
        }
    }

    private func stopOwnedPlayback() {
        playbackGate.revoke()
        playbackRequestID = nil
        let player = playbackPlayer.map { PronunciationSendableBox(value: $0) }
        playbackPlayer = nil
        if let player { AudioSessionCoordinator.shared.performPlaybackWork { player.value.stop() } }
    }

    private func releaseOwnedClip() {
        stopOwnedPlayback()
        let url = ownedClip?.url
        ownedClip = nil
        finalizingClipURL = nil
        if let url {
            AudioSessionCoordinator.shared.performPlaybackWork { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func reconcileShadowScope() {
        let current = currentShadowScope
        if let retained = shadowMic.retainedScope, retained != current {
            clearShadowRecording()
        } else if let ownedClip, ownedClip.scope != current {
            releaseOwnedClip()
        }
    }

    private func clearShadowRecording() {
        recordingGate.revoke()
        shadowMic.invalidate()
        recorderTimeout?.cancel()
        recorderTimeout = nil
        let activeRecorder = recorder.map { PronunciationSendableBox(value: $0) }
        recorder = nil
        let abandonedURL = pendingRecordingURL
        pendingRecordingURL = nil
        AudioSessionCoordinator.shared.performPlaybackWork {
            activeRecorder?.value.stop()
            if activeRecorder != nil, let abandonedURL { try? FileManager.default.removeItem(at: abandonedURL) }
        }
        releaseOwnedClip()
        micStatusFailure = nil
    }

    private func playRecordedShadow(expectedURL: URL) {
        guard hasRecordedClip, let ownedClip, ownedClip.url == expectedURL,
              ownedClip.scope == currentShadowScope else { return }
        let expectedScope = ownedClip.scope
        micStatusFailure = nil
        retireWordAudio()
        stopOwnedPlayback()
        let id = UUID()
        let gate = playbackGate
        playbackRequestID = id
        gate.arm(id)
        fenceOwnerChange(gate: gate, id: id)
        let current: @MainActor () -> Bool = {
            playbackRequestID == id && gate.permits(id) && hasRecordedClip
                && self.ownedClip?.url == expectedURL && currentShadowScope == expectedScope
        }
        AudioSessionCoordinator.shared.activate(category: .playback, mode: .default, options: []) { error in
            guard current() else { return }
            if error != nil {
                stopOwnedPlayback()
                micStatusFailure = .audioUnavailable
                return
            }
            AudioSessionCoordinator.shared.performPlaybackWork {
                guard gate.permits(id) else { return }
                let result: Result<PronunciationSendableBox<AVAudioPlayer>, NSError>
                do {
                    let p = try AVAudioPlayer(contentsOf: expectedURL)
                    guard p.prepareToPlay() else {
                        p.stop()
                        throw NSError(domain: "PronunciationLab", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "Playback could not prepare."])
                    }
                    result = .success(PronunciationSendableBox(value: p))
                } catch {
                    result = .failure(error as NSError)
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard current() else {
                            if case .success(let box) = result {
                                AudioSessionCoordinator.shared.performPlaybackWork { box.value.stop() }
                            }
                            return
                        }
                        switch result {
                        case .failure:
                            stopOwnedPlayback()
                            micStatusFailure = .audioUnavailable
                        case .success(let box):
                            playbackPlayer = box.value
                            AudioSessionCoordinator.shared.performPlaybackWork {
                                let started = gate.startOnce(id) { box.value.play() }
                                DispatchQueue.main.async {
                                    MainActor.assumeIsolated {
                                        guard current(), started != true else { return }
                                        stopOwnedPlayback()
                                        micStatusFailure = .audioUnavailable
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func stopAllAudio() {
        labIsMounted = false
        earMountedVisit = nil
        earQuestionReceipt = UUID()
        shadowVisitID = nil
        clearShadowRecording()
        retireWordAudio()
    }
}

/// Single-use native start authorization shared between UI retirement and the serial audio queue.
/// The lock linearizes cancellation and the actual native start operation; preparation and
/// cleanup never hold this lock.
final class ShadowHardwareStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var token: UUID?
    private var consumed = false

    func arm(_ id: UUID) {
        lock.withLock { token = id; consumed = false }
    }
    func permits(_ id: UUID) -> Bool {
        lock.withLock { token == id }
    }
    func revoke(_ id: UUID? = nil) {
        lock.withLock {
            if id == nil || token == id { token = nil; consumed = false }
        }
    }
    func startOnce(_ id: UUID, _ action: () -> Bool) -> Bool? {
        lock.withLock {
            guard token == id, !consumed else { return nil }
            consumed = true
            return action()
        }
    }
}

private struct PronunciationSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

private struct ShadowOwnedClip {
    let scope: ShadowMicScope
    let url: URL
}

struct ShadowMicScope: Equatable, Sendable {
    let visit: UUID
    let profileReceipt: UUID
    // Same-ID restore invalidates saved routes even when the practice session is unchanged.
    let savedRoutesReceipt: UUID
    let clip: Int
}

struct ShadowMicRequest: Equatable, Sendable {
    let id = UUID()
    let scope: ShadowMicScope
}

struct ShadowMicTake: Equatable, Sendable {
    let id = UUID()
    let scope: ShadowMicScope
}

enum ShadowMicPermissionOutcome: Equatable {
    case ignored
    case denied
    case record(ShadowMicTake)
}

/// Main-actor UI uses this value for ownership; no AV or filesystem dependency.
struct ShadowMicOwnership {
    private var pending: ShadowMicRequest?
    private(set) var activeTake: ShadowMicTake?

    var retainedScope: ShadowMicScope? { activeTake?.scope ?? pending?.scope }

    mutating func beginPermission(
        expectedScope: ShadowMicScope,
        currentScope: ShadowMicScope?
    ) -> ShadowMicRequest? {
        guard expectedScope == currentScope, pending == nil, activeTake == nil else { return nil }
        let request = ShadowMicRequest(scope: expectedScope)
        pending = request
        return request
    }

    mutating func resolvePermission(
        _ request: ShadowMicRequest,
        currentScope: ShadowMicScope?,
        granted: Bool
    ) -> ShadowMicPermissionOutcome {
        guard pending == request else { return .ignored }
        pending = nil
        guard currentScope == request.scope else { return .ignored }
        guard granted else { return .denied }
        let take = ShadowMicTake(scope: request.scope)
        activeTake = take
        return .record(take)
    }

    mutating func finishTake(_ id: UUID) -> ShadowMicTake? {
        guard let activeTake, activeTake.id == id else { return nil }
        self.activeTake = nil
        return activeTake
    }

    mutating func invalidate() {
        pending = nil
        activeTake = nil
    }
}
