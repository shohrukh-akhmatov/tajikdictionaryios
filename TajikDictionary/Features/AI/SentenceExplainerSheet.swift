import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// Parent-issued authority, not a sentence or learner sampled again in a sheet.
struct SentenceExplanationRequest: Identifiable {
    let id = UUID()
    let owner: WordGameLaunchOrigin
    let readerVisit: UUID
    let readerText: String
    let sentence: String
    let mode: DictionaryMode
    let repositoryID: ObjectIdentifier
    var sourceLanguage: Language? = nil

    func matches(owner: WordGameLaunchOrigin?, visit: UUID?, readerText: String,
                 mode: DictionaryMode, repositoryID: ObjectIdentifier?, sourceLanguage: Language? = nil) -> Bool {
        self.owner == owner && readerVisit == visit && self.mode == mode &&
            self.repositoryID == repositoryID && self.readerText.utf8.elementsEqual(readerText.utf8) &&
            self.sourceLanguage == sourceLanguage
    }
}

/// Actual one-visit attempt fence. Completion is one-use even if the same
/// rendered token goes A→B→A or a retained completion is invoked twice.
struct SentenceExplanationAttemptFence {
    struct Attempt: Equatable {
        let mount: UUID
        let id: UUID
        let tokenID: String
    }

    private(set) var mount: UUID?
    private(set) var current: Attempt?
    private(set) var revision = UUID()
    private(set) var controlEpoch = UUID()
    private var completed = false
    private var retired = false

    mutating func begin() -> UUID? {
        guard !retired, mount == nil else { return nil }
        let value = UUID()
        mount = value
        return value
    }

    mutating func select(mount: UUID, tokenID: String) -> Attempt? {
        guard self.mount == mount, !retired else { return nil }
        let attempt = Attempt(mount: mount, id: UUID(), tokenID: tokenID)
        current = attempt
        revision = UUID()
        completed = false
        return attempt
    }

    func allows(_ attempt: Attempt, tokenID: String?) -> Bool {
        !retired && mount == attempt.mount && current == attempt && tokenID == attempt.tokenID
    }

    mutating func claimCompletion(_ attempt: Attempt, tokenID: String?, authorityCurrent: Bool) -> Bool {
        guard authorityCurrent, allows(attempt, tokenID: tokenID), !completed else { return false }
        completed = true
        return true
    }

    func allowsControl(mount: UUID, epoch: UUID) -> Bool {
        !retired && self.mount == mount && controlEpoch == epoch
    }

    func allowsGrammar(mount: UUID, attempt: Attempt?, revision: UUID) -> Bool {
        !retired && self.mount == mount && current == attempt && self.revision == revision
    }

    /// A grammar destination is an explicit departure from the token attempt,
    /// not a new mounted Sheet. Returning requires a new token tap.
    mutating func invalidateAttempt() {
        current = nil
        revision = UUID()
        completed = true
    }

    /// Rotate at both push and actual pop. Controls rendered behind the
    /// destination are not fresh controls after returning from it.
    mutating func departOrReturn() {
        controlEpoch = UUID()
        invalidateAttempt()
    }

    mutating func retire() {
        retired = true
        mount = nil
        current = nil
        revision = UUID()
        controlEpoch = UUID()
    }
}

private struct SentenceGrammarRoute: Identifiable, Hashable {
    let id = UUID()
    let topicID: String
    let mount: UUID
}

/// The Reader can supply documents much larger than a dictionary example.
/// Reject an oversized breakdown before creating token/grammar UI; the
/// original document is untouched and no lookup allowance is consumed.
enum SentenceBreakdownAdmission {
    enum AudioChoice: Equatable {
        case bundled(String)
        case synthesized(String)
        case unavailable
    }

    static let maximumUTF8Bytes = 4_000

    static func permitsAnalysis(_ sentence: String) -> Bool {
        sentence.utf8.count <= maximumUTF8Bytes
    }

    static func sourceLanguage(readerRoute: Bool, readerSource: Language?,
                               exampleSource: Language?) -> Language? {
        readerRoute ? readerSource : exampleSource
    }

    static func speechLocale(_ language: Language?) -> String? {
        switch language {
        case .english: return "en-US"
        case .russian: return "ru-RU"
        case .tajik: return "tg-TJ"
        case .uzbek: return "uz-UZ"
        case nil: return nil
        }
    }

    static func audioChoice(language: Language?, bundledAsset: String?, exactVoiceAvailable: Bool) -> AudioChoice {
        guard let locale = speechLocale(language) else { return .unavailable }
        if let bundledAsset, !bundledAsset.isEmpty { return .bundled(bundledAsset) }
        return exactVoiceAvailable ? .synthesized(locale) : .unavailable
    }
}

private struct SentenceExplanationAuthority {
    let owner: WordGameLaunchOrigin
    let mode: DictionaryMode
    let sentence: String
    let repositoryID: ObjectIdentifier
    let requestID: UUID?
    let dictionaryEpoch: UUID?
    let sourceLanguage: Language?
}

@MainActor
struct SentenceExplainerSheet: View {
    let sentenceText: String
    // Explicit example metadata only; a Reader route uses its own frozen source.
    var sourceLanguage: Language? = nil
    var readerMode: DictionaryMode? = nil
    var readerRequest: SentenceExplanationRequest? = nil
    var parentCurrent: @MainActor () -> Bool = { false }
    @State private var blocked = false
    @State private var translationAllowanceUnavailable = false
    var onClose: () -> Void = {}

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase

    @State private var tokens: [ExplainedSentenceToken] = []
    @State private var patterns: [SentenceGrammarPattern] = []
    @State private var selectedToken: ExplainedSentenceToken?
    @State private var tokenGloss: String?
    @State private var tokenIpa: String?
    @State private var isLoading = true
    @State private var analysisTooLong = false
    @State private var speechGeneration = UUID()
    @State private var speechUnavailable = false
    @State private var usingBundledSpeech = false
    @State private var breakdownAudio = BundledSentenceAudioPlayer()
    @State private var lookupLoading = false
    @State private var lookupUnavailable = false
    @State private var authority: SentenceExplanationAuthority?
    @State private var fence = SentenceExplanationAttemptFence()
    @State private var lookupTask: Task<Void, Never>?
    @State private var grammarRoute: SentenceGrammarRoute?

    private var current: Bool {
        guard let authority, fence.mount != nil, scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              authority.owner.isCurrent(settings: settings, context: context, origin: mountedOrigin),
              authority.sentence.utf8.elementsEqual(sentenceText.utf8),
              repository.map({ ObjectIdentifier($0) }) == authority.repositoryID else { return false }
        if let request = readerRequest {
            return authority.requestID == request.id && readerMode == request.mode &&
                request.sentence.utf8.elementsEqual(authority.sentence.utf8) &&
                authority.sourceLanguage == request.sourceLanguage && parentCurrent()
        }
        return readerMode == nil && authority.requestID == nil &&
            authority.mode == settings.mode && authority.dictionaryEpoch == settings.dictionaryModeActivation &&
            authority.sourceLanguage == sourceLanguage
    }

    var body: some View {
        let renderedMount = fence.mount
        let renderedAttempt = fence.current
        let renderedRevision = fence.revision
        let renderedControlEpoch = fence.controlEpoch
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !current {
                        Text("Sentence breakdown unavailable")
                            .foregroundStyle(AppTheme.textSecondary)
                    } else if analysisTooLong {
                        Text(AppLanguage.localized("Please check a shorter passage."))
                            .foregroundStyle(AppTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    } else {
                    AppCard(cornerRadius: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Target Sentence")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                Spacer()
                                let choice = currentAudioChoice
                                if choice != .unavailable {
                                    Button {
                                        guard let renderedMount else { return }
                                        speak(choice, mount: renderedMount, controlEpoch: renderedControlEpoch)
                                    } label: {
                                        Label(AppLanguage.localized("Listen"), systemImage: "speaker.wave.2.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                } else {
                                    Text(AppLanguage.localized("Listening audio unavailable"))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            Text("\"\(sentenceText)\"")
                                .font(.title3.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                            if speechUnavailable {
                                Text(AppLanguage.localized("Listening audio unavailable"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        .padding(16)
                    }

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Analyzing tokens & grammar offline…")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else {
                        Text("Tap a word to inspect POS & gloss")
                            .font(.headline)

                        FlowLayout(spacing: 8) {
                            ForEach(tokens) { tok in
                                let isSelected = selectedToken?.id == tok.id
                                Button {
                                    if let renderedMount {
                                        beginLookup(tok, mount: renderedMount, controlEpoch: renderedControlEpoch)
                                    }
                                } label: {
                                    VStack(spacing: 2) {
                                        Text(tok.word)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Text(tok.pos)
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        isSelected ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                        in: RoundedRectangle(cornerRadius: 8)
                                    )
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }

                        if translationAllowanceUnavailable {
                            Text(AppLanguage.localized("Today's translation allowance is unavailable."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        } else if blocked {
                            StudyUpgrade("Unlock unlimited reader translations or try again tomorrow.", hiddenMessage: AppLanguage.localized("Today’s translation limit is reached. Keep reading and try again tomorrow."))
                        } else if let tok = selectedToken {
                            AppCard(backgroundColor: AppTheme.accent.opacity(0.08)) {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(tok.word).font(.headline)
                                        PosBadge(label: tok.pos)
                                        if let tokenIpa, !tokenIpa.isEmpty {
                                            Text(tokenIpa)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        Spacer()
                                    }

                                    Text(tok.roleNote)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)

                                    if lookupLoading {
                                        ProgressView()
                                    } else if lookupUnavailable {
                                        Text("Dictionary lookup unavailable.")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    } else if let tokenGloss, !tokenGloss.isEmpty {
                                        Text("Meaning: \(tokenGloss)")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(AppTheme.textPrimary)
                                    } else {
                                        Text("No dictionary gloss found for '\(tok.normalized)'.")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }

                                    if let gId = tok.grammarTopicId {
                                        Button {
                                            guard let renderedMount, let renderedAttempt,
                                                  selectedToken == tok,
                                                  fence.allows(renderedAttempt, tokenID: tok.id) else { return }
                                            openGrammar(gId, mount: renderedMount, attempt: renderedAttempt, revision: renderedRevision)
                                        } label: {
                                            Label("Study Grammar Topic \(gId)", systemImage: "text.book.closed.fill")
                                                .font(.caption.bold())
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        .buttonStyle(.adaptivePlain)
                                    }
                                }
                                .padding(14)
                            }
                        }

                        if !patterns.isEmpty {
                            Text("Detected Grammar Patterns")
                                .font(.headline)
                                .padding(.top, 4)

                            ForEach(patterns) { pattern in
                                AppCard {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(pattern.title)
                                            .font(.subheadline.weight(.bold))
                                        Text(pattern.explanation)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                        Button {
                                            guard let renderedMount, patterns.contains(pattern) else { return }
                                            openGrammar(pattern.grammarTopicId, mount: renderedMount, attempt: renderedAttempt, revision: renderedRevision)
                                        } label: {
                                            Label("Open Lesson \(pattern.grammarTopicId)", systemImage: "arrow.right.circle.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        .buttonStyle(.adaptivePlain)
                                    }
                                    .padding(14)
                                }
                            }
                        }
                    }
                    }
                }
                .padding()
            }
            .background(AppTheme.background)
            .navigationTitle("Sentence Breakdown")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { retire(); onClose() }
                }
            }
            .navigationDestination(item: Binding(
                get: { grammarRoute },
                set: { value in
                    // Only our own checked action may install a destination.
                    // The native Back setter retires controls before exposing
                    // the old root again, without minting another mount.
                    if value == nil, grammarRoute != nil {
                        fence.departOrReturn()
                        grammarRoute = nil
                    }
                }
            )) { route in
                // A genuine local lesson push retains this Sheet's mounted
                // authority; a stale destination cannot remint that authority.
                if current, grammarRoute?.id == route.id, fence.mount == route.mount {
                    GrammarTopicLessonView(topicId: route.topicID, repository: GrammarRepository())
                } else {
                    Text("Sentence breakdown unavailable")
                }
            }
        }
        .onAppear { mount() }
        .onDisappear { retire() }
        .onChange(of: current) { _, allowed in
            if !allowed { retire() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retire() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retire()
        }
        .onChange(of: breakdownAudio.loadError) { _, error in
            // Failure after a truly submitted bundled play is not a reason to
            // automatically replay a partly heard sentence in another voice.
            if error != nil && usingBundledSpeech && current && grammarRoute == nil {
                speechUnavailable = true
            }
        }
    }

    private var currentAudioChoice: SentenceBreakdownAdmission.AudioChoice {
        guard current, !analysisTooLong, let authority, let source = authority.sourceLanguage,
              let locale = SentenceBreakdownAdmission.speechLocale(source) else { return .unavailable }
        let asset = PrebundledAudioCatalog.shared.audioAsset(for: source,
            text: authority.sentence.trimmingCharacters(in: .whitespacesAndNewlines))
        return SentenceBreakdownAdmission.audioChoice(language: source, bundledAsset: asset,
            exactVoiceAvailable: AVSpeechSynthesisVoice(language: locale) != nil)
    }

    @MainActor
    private func retireOwnSpeech() {
        speechGeneration = UUID()
        speechUnavailable = false
        usingBundledSpeech = false
        // This instance belongs only to the current breakdown sheet.
        breakdownAudio.stop()
    }

    @MainActor
    private func speak(_ choice: SentenceBreakdownAdmission.AudioChoice, mount: UUID, controlEpoch: UUID) {
        guard choice != .unavailable, choice == currentAudioChoice,
              fence.allowsControl(mount: mount, epoch: controlEpoch), grammarRoute == nil,
              let authority, let source = authority.sourceLanguage,
              let locale = SentenceBreakdownAdmission.speechLocale(source) else { return }
        retireOwnSpeech()
        let generation = speechGeneration
        func admitted() -> Bool {
            current && !analysisTooLong && grammarRoute == nil && speechGeneration == generation &&
                fence.allowsControl(mount: mount, epoch: controlEpoch) &&
                self.authority?.sourceLanguage == source &&
                self.authority?.sentence.utf8.elementsEqual(authority.sentence.utf8) == true
        }
        func synthesize() {
            guard admitted() else { return }
            usingBundledSpeech = false
            guard AVSpeechSynthesisVoice(language: locale) != nil else {
                speechUnavailable = true
                return
            }
            SpeechSpeaker.shared.speak(authority.sentence, localeIdentifier: locale,
                rate: settings.avSpeechRate, admit: admitted, onSubmission: { outcome in
                    guard admitted() else { return }
                    if outcome == .unavailable { speechUnavailable = true }
                })
        }
        switch choice {
        case .bundled(let asset):
            guard admitted(),
                  PrebundledAudioCatalog.shared.audioAsset(for: source,
                    text: authority.sentence.trimmingCharacters(in: .whitespacesAndNewlines)) == asset else { return }
            usingBundledSpeech = true
            // An explicit current user play may replace the existing shared
            // utterance, as the original speech control did. Retirement stops
            // only the sheet-owned bundled instance, never another caller.
            SpeechSpeaker.shared.stop()
            breakdownAudio.setRate(settings.avSpeechRate < 0.42 ? 0.75 : 1.0)
            breakdownAudio.play(filename: asset, admit: admitted, onFailure: synthesize)
        case .synthesized:
            synthesize()
        case .unavailable:
            break
        }
    }

    @MainActor
    private func mount() {
        guard fence.begin() != nil else { return }
        guard scenePhase == .active,
              let owner = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              let repository else { retire(); return }
        let repositoryID = ObjectIdentifier(repository)
        if let request = readerRequest {
            guard readerMode == request.mode, request.owner == owner, request.repositoryID == repositoryID,
                  request.sentence.utf8.elementsEqual(sentenceText.utf8), parentCurrent()
            else { retire(); return }
            authority = .init(owner: request.owner, mode: request.mode, sentence: request.sentence,
                              repositoryID: request.repositoryID, requestID: request.id, dictionaryEpoch: nil,
                              sourceLanguage: SentenceBreakdownAdmission.sourceLanguage(readerRoute: true,
                                  readerSource: request.sourceLanguage, exampleSource: sourceLanguage))
        } else {
            // Existing non-reader callers retain their non-metered lookup, but
            // the dictionary direction is frozen at admission, not after await.
            guard readerMode == nil else { retire(); return }
            authority = .init(owner: owner, mode: settings.mode, sentence: sentenceText,
                              repositoryID: repositoryID, requestID: nil,
                              dictionaryEpoch: settings.dictionaryModeActivation,
                              sourceLanguage: SentenceBreakdownAdmission.sourceLanguage(readerRoute: false,
                                  readerSource: nil, exampleSource: sourceLanguage))
        }
        guard current, let authority else { retire(); return }
        guard SentenceBreakdownAdmission.permitsAnalysis(authority.sentence) else {
            analysisTooLong = true
            isLoading = false
            return
        }
        let analyzed = SentenceExplainerAnalyzer.analyze(sentence: authority.sentence)
        tokens = analyzed.tokens
        patterns = analyzed.patterns
        isLoading = false
        if readerRequest == nil, let first = tokens.first, let mount = fence.mount {
            beginLookup(first, mount: mount, controlEpoch: fence.controlEpoch)
        }
    }

    /// Invoke only from a rendered token/pattern control after matching it.
    /// All receipt/attempt checks precede the synchronous local navigation.
    @MainActor
    private func openGrammar(_ topicID: String, mount: UUID,
                             attempt: SentenceExplanationAttemptFence.Attempt?, revision: UUID) {
        guard current, fence.allowsGrammar(mount: mount, attempt: attempt, revision: revision),
              grammarRoute == nil, !topicID.isEmpty else { return }
        fence.departOrReturn()
        retireOwnSpeech()
        lookupTask?.cancel()
        lookupTask = nil
        selectedToken = nil
        tokenGloss = nil
        tokenIpa = nil
        blocked = false
        translationAllowanceUnavailable = false
        lookupLoading = false
        lookupUnavailable = false
        grammarRoute = .init(topicID: topicID, mount: mount)
    }

    @MainActor
    private func retire() {
        fence.retire()
        retireOwnSpeech()
        lookupTask?.cancel()
        lookupTask = nil
        authority = nil
        grammarRoute = nil
        tokens = []
        patterns = []
        selectedToken = nil
        tokenGloss = nil
        tokenIpa = nil
        blocked = false
        translationAllowanceUnavailable = false
        lookupLoading = false
        lookupUnavailable = false
        isLoading = false
        analysisTooLong = false
    }

    @MainActor
    private func beginLookup(_ token: ExplainedSentenceToken, mount: UUID, controlEpoch: UUID) {
        guard current, grammarRoute == nil, fence.allowsControl(mount: mount, epoch: controlEpoch), tokens.contains(token), let attempt = fence.select(mount: mount, tokenID: token.id)
        else { return }
        lookupTask?.cancel()
        selectedToken = token
        tokenGloss = nil
        tokenIpa = nil
        blocked = false
        translationAllowanceUnavailable = false
        lookupUnavailable = false
        lookupLoading = true
        lookupTask = Task { @MainActor in
            await lookupGloss(for: token, attempt: attempt)
        }
    }

    @MainActor
    private func lookupGloss(for token: ExplainedSentenceToken,
                             attempt: SentenceExplanationAttemptFence.Attempt) async {
        func eligible() -> Bool {
            !Task.isCancelled && current && grammarRoute == nil && fence.allows(attempt, tokenID: selectedToken?.id)
        }
        guard eligible(), let authority, let repository else { return }
        defer { if eligible() { lookupLoading = false } }
        do {
            if authority.requestID != nil {
                let translation = try await repository.readingTranslation(token.normalized, mode: authority.mode,
                    sourceLanguage: readerRequest?.sourceLanguage)
                guard eligible() else { return }
                guard let (detail, summary) = translation else { return }
                // There is no suspension between the fresh receipt/attempt
                // check and the existing synchronous installation allowance.
                let admittedAtCompletion = eligible()
                guard fence.claimCompletion(attempt, tokenID: selectedToken?.id, authorityCurrent: admittedAtCompletion),
                      eligible() else { return }
                let allowanceDate = Date.now
                let admitted = settings.consume(.translations, now: allowanceDate)
                guard eligible() else { return }
                guard admitted else {
                    if settings.allowanceStorageUnavailable(.translations, now: allowanceDate) {
                        translationAllowanceUnavailable = true
                    } else {
                        blocked = true
                    }
                    return
                }
                tokenGloss = summary
                tokenIpa = detail.entry.ipa
                return
            }
            guard !token.normalized.isEmpty else { return }
            let outcome = try await repository.search(query: token.normalized, mode: authority.mode, limit: 3)
            guard eligible(), let hit = outcome.results.first else { return }
            let entry = try await repository.entry(id: hit.id)
            let admittedAtCompletion = eligible()
            guard fence.claimCompletion(attempt, tokenID: selectedToken?.id, authorityCurrent: admittedAtCompletion),
                  eligible() else { return }
            tokenGloss = hit.preview
            tokenIpa = entry?.ipa
        } catch {
            guard eligible() else { return }
            lookupUnavailable = true
        }
    }
}
