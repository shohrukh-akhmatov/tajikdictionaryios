import SwiftData
import SwiftUI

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

private struct SentenceExplanationAuthority {
    let owner: WordGameLaunchOrigin
    let mode: DictionaryMode
    let sentence: String
    let repositoryID: ObjectIdentifier
    let requestID: UUID?
    let dictionaryEpoch: UUID?
}

struct SentenceExplainerSheet: View {
    let sentenceText: String
    var readerMode: DictionaryMode? = nil
    var readerRequest: SentenceExplanationRequest? = nil
    var parentCurrent: @MainActor () -> Bool = { false }
    @State private var blocked = false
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
    @State private var lookupLoading = false
    @State private var lookupUnavailable = false
    @State private var authority: SentenceExplanationAuthority?
    @State private var fence = SentenceExplanationAttemptFence()
    @State private var lookupTask: Task<Void, Never>?
    @State private var grammarRoute: SentenceGrammarRoute?

    private var current: Bool {
        guard let authority, fence.mount != nil, scenePhase == .active,
              authority.owner.isCurrent(settings: settings, context: context, origin: mountedOrigin),
              authority.sentence.utf8.elementsEqual(sentenceText.utf8),
              repository.map({ ObjectIdentifier($0) }) == authority.repositoryID else { return false }
        if let request = readerRequest {
            return authority.requestID == request.id && readerMode == request.mode &&
                request.sentence.utf8.elementsEqual(authority.sentence.utf8) && parentCurrent()
        }
        return readerMode == nil && authority.requestID == nil &&
            authority.mode == settings.mode && authority.dictionaryEpoch == settings.dictionaryModeActivation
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
                    } else {
                    AppCard(cornerRadius: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Target Sentence")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                Spacer()
                                Button {
                                    guard let renderedMount, fence.allowsControl(mount: renderedMount, epoch: renderedControlEpoch),
                                          current, grammarRoute == nil,
                                          let authority else { return }
                                    SpeechSpeaker.shared.speak(
                                        authority.sentence,
                                        language: authority.mode.partner,
                                        rate: settings.avSpeechRate
                                    )
                                } label: {
                                    Label("Listen", systemImage: "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                            Text("\"\(sentenceText)\"")
                                .font(.title3.bold())
                                .foregroundStyle(AppTheme.textPrimary)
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

                        if blocked {
                            StudyUpgrade("Unlock unlimited reader translations or try again tomorrow.")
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
                              repositoryID: request.repositoryID, requestID: request.id, dictionaryEpoch: nil)
        } else {
            // Existing non-reader callers retain their non-metered lookup, but
            // the dictionary direction is frozen at admission, not after await.
            guard readerMode == nil else { retire(); return }
            authority = .init(owner: owner, mode: settings.mode, sentence: sentenceText,
                              repositoryID: repositoryID, requestID: nil,
                              dictionaryEpoch: settings.dictionaryModeActivation)
        }
        guard current else { retire(); return }
        let analyzed = SentenceExplainerAnalyzer.analyze(sentence: sentenceText)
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
        lookupTask?.cancel()
        lookupTask = nil
        selectedToken = nil
        tokenGloss = nil
        tokenIpa = nil
        blocked = false
        lookupLoading = false
        lookupUnavailable = false
        grammarRoute = .init(topicID: topicID, mount: mount)
    }

    @MainActor
    private func retire() {
        fence.retire()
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
        lookupLoading = false
        lookupUnavailable = false
        isLoading = false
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
                let admitted = settings.consume(.translations)
                guard eligible() else { return }
                guard admitted else { blocked = true; return }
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
