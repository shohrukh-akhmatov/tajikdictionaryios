import AVFoundation
import Foundation
import SwiftUI
import SwiftData
import UIKit

private struct GradedNarrationVoiceBox: @unchecked Sendable {
    let voice: AVSpeechSynthesisVoice?
}

struct GradedStoryQuestion: Codable, Identifiable, Sendable {
    var id: String
    var prompt: String
    var options: [String]
    var answerIndex: Int
    var explanation: String

    enum CodingKeys: String, CodingKey {
        case id, prompt, options, explanation
        case answerIndex = "answer_index"
    }
}

struct GradedStoryToken: Codable, Sendable {
    var w: String
    var id: Int64
    var freq: Int
    var lemma: String
}

struct GradedStory: Codable, Identifiable, Sendable {
    var id: String
    var level: String
    var title: String
    var genre: String
    var text: String
    var wordCount: Int
    var targetWords: [String]
    var questions: [GradedStoryQuestion]
    var connectedSpeechNotes: [String]
    var tokens: [GradedStoryToken]

    enum CodingKeys: String, CodingKey {
        case id, level, title, genre, text, questions, tokens
        case wordCount = "word_count"
        case targetWords = "target_words"
        case connectedSpeechNotes = "connected_speech_notes"
    }
}

enum GradedStoryNarrationInput {
    static func permitsVoice(language: String, isDefaultQuality: Bool, hasSpecialTraits: Bool) -> Bool {
        language == "en-US" && isDefaultQuality && !hasSpecialTraits
    }

    // Conservative app bound; the pinned bundled catalog fits without clipping.
    static func completeText(_ prose: String, voiceAvailable: Bool) -> String? {
        guard voiceAvailable, prose.utf16.count <= 4_096 else { return nil }
        let text = prose.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

struct GradedStoryNarrationOrigin: Equatable {
    let owner: WordGameLaunchOrigin
    let visit: UUID
    let storyID: [UInt8]
    let prose: [UInt8]
}

/// Frozen only by the original admitted Reader Browse tap. The child
/// cannot substitute its newly sampled owner for this launch.
struct GradedReaderLaunchReceipt: Equatable {
    let id: UUID
    let owner: WordGameLaunchOrigin
    let readerVisit: UUID
    let repositoryID: ObjectIdentifier

    func admits(owner observed: WordGameLaunchOrigin?, repositoryID observedRepository: ObjectIdentifier?) -> Bool {
        owner == observed && repositoryID == observedRepository
    }
}

/// Public read-only lookup is not the registered phrase/quiz/narration receipt.
struct GradedStoryWordLookupAuthority: Equatable {
    let launchID: UUID
    let owner: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let publicReadOnly: Bool

    static func publicGuest(original: GradedReaderPublicLaunchReceipt?, mounted: GradedReaderPublicLaunchReceipt?,
                            registeredLaunchAbsent: Bool, owner observed: WordGameLaunchOrigin?,
                            repositoryID: ObjectIdentifier?, mode: DictionaryMode,
                            foreground: Bool, catalogConfirmed: Bool) -> Self? {
        guard foreground, catalogConfirmed, registeredLaunchAbsent,
              let original, original == mounted, original.admits(owner: observed, repositoryID: repositoryID),
              original.owner.mode == mode, mode.partner == .english else { return nil }
        return .init(launchID: original.id, owner: original.owner, repositoryID: original.repositoryID,
                     publicReadOnly: true)
    }
}

struct GradedStoryLookupSource: Equatable {
    let launchID: UUID
    let owner: WordGameLaunchOrigin
    let storyVisit: UUID
    let generation: UUID
    let storyID: [UInt8]
    let prose: [UInt8]
    let word: [UInt8]
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    var publicReadOnly = false

    func matches(launchID: UUID?, owner: WordGameLaunchOrigin?, storyVisit: UUID, generation: UUID,
                 storyID: String?, prose: String?, word: String?, repositoryID: ObjectIdentifier?,
                 mode: DictionaryMode, foreground: Bool, phraseMode: Bool, publicReadOnly: Bool = false) -> Bool {
        foreground && !phraseMode && self.publicReadOnly == publicReadOnly &&
            self.launchID == launchID && self.owner == owner &&
            self.storyVisit == storyVisit && self.generation == generation &&
            storyID.map { Array($0.utf8) == self.storyID } == true &&
            prose.map { Array($0.utf8) == self.prose } == true &&
            word.map { Array($0.utf8) == self.word } == true &&
            self.repositoryID == repositoryID && self.mode == mode
    }
}

private struct GradedReadersEnvelope: Codable, Sendable {
    var stories: [GradedStory]
}

/// Catalogue contents are immutable bundled public data. The attempt scope
/// prevents delayed reads from publishing into another visible route.
struct GradedReaderCatalogScope: Equatable {
    let visit: UUID
    let registeredLaunch: GradedReaderLaunchReceipt?
    let publicLaunch: GradedReaderPublicLaunchReceipt?
    let mountedRegistered: GradedReaderLaunchReceipt?
    let mountedPublic: GradedReaderPublicLaunchReceipt?
    let owner: WordGameLaunchOrigin?
    let ownerProfileBytes: [UInt8]?
    let repositoryID: ObjectIdentifier?
    let publicReadOnly: Bool
}

struct GradedReaderCatalogLoadState {
    enum Phase: Equatable { case idle, loading, ready, unavailable(UUID) }
    enum Completion: Equatable { case ignored, retired, confirmed, unavailable }
    struct Attempt: Equatable {
        let id: UUID
        let scope: GradedReaderCatalogScope
    }

    private(set) var phase: Phase = .idle
    private(set) var activeAttempt: Attempt?

    static func reconciledVisit(_ existing: UUID?, visible: Bool, foreground: Bool, eligible: Bool) -> UUID? {
        guard visible, foreground, eligible else { return nil }
        return existing ?? UUID()
    }

    mutating func begin(scope: GradedReaderCatalogScope?, retry: UUID? = nil,
                        renderedRetryScope: GradedReaderCatalogScope? = nil) -> Attempt? {
        // One physical read remains outstanding until its actual callback.
        guard activeAttempt == nil, let scope else { return nil }
        switch phase {
        case .idle: guard retry == nil, renderedRetryScope == nil else { return nil }
        case .unavailable(let ticket):
            guard retry == ticket, renderedRetryScope == scope else { return nil }
        case .loading, .ready: return nil
        }
        let attempt = Attempt(id: UUID(), scope: scope)
        activeAttempt = attempt
        phase = .loading
        return attempt
    }

    mutating func finish(id: UUID, currentScope: GradedReaderCatalogScope?, loaded: Bool) -> Completion {
        guard let attempt = activeAttempt, attempt.id == id else { return .ignored }
        activeAttempt = nil
        guard currentScope == attempt.scope else {
            phase = .idle
            return .retired
        }
        if loaded {
            phase = .ready
            return .confirmed
        }
        phase = .unavailable(UUID())
        return .unavailable
    }
}

struct KnownCoverageCalculator {
    private static let stopWords: Set<String> = [
        "a", "an", "the", "of", "to", "and", "or", "in", "on", "at", "for", "with", "from", "by",
        "as", "is", "are", "was", "were", "be", "been", "being", "it", "its", "he", "she", "they",
        "we", "you", "i", "me", "him", "her", "us", "them", "my", "your", "his", "our", "their",
        "this", "that", "these", "those", "not", "no", "do", "does", "did", "have", "has", "had",
        "can", "could", "will", "would", "but", "so", "if", "when", "where", "who", "what", "how",
    ]

    static func knownKeys(from flashcards: [FlashcardProgress]) -> Set<String> {
        Set(flashcards.compactMap { card -> String? in
            // The bundled graded stories are English. Do not assume a
            // same-spelling card in another language is English evidence.
            guard card.lang.utf8.elementsEqual(Language.english.rawValue.utf8),
                  !card.isSuspended, card.vocabState != VocabState.suspended.rawValue,
                  card.isKnownSkipped || card.vocabState == "KNOWN" || card.vocabState == "REVIEW" ||
                    card.stabilityDays >= 5.0 || card.masteryStage >= 2 else { return nil }
            let key = TextNormalizer.searchKey(card.headword)
            return key.isEmpty ? nil : key
        })
    }

    static func calculateCoverage(text: String, knownHeadwords: Set<String>) -> Double {
        let tokens = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return 1.0 }
        let knownCount = tokens.filter { $0.count <= 2 || stopWords.contains($0) || knownHeadwords.contains($0) }.count
        return Double(knownCount) / Double(tokens.count)
    }

    static func estimateCoverage(story: GradedStory, knownKeys: Set<String>, vocabFloorRank: Int) -> Int {
        let rawWords = story.text
            .components(separatedBy: .whitespacesAndNewlines)
            .map { TextNormalizer.searchKey($0) }
            .filter { !$0.isEmpty }
        guard !rawWords.isEmpty else { return 100 }

        let minFreqCutoff: Int = switch vocabFloorRank {
        case 4500...: 55
        case 2500...: 65
        case 1200...: 75
        case 500...: 85
        default: 101
        }
        let knownTokenWords = Set(
            story.tokens.filter { tok in
                let lemmaKey = TextNormalizer.searchKey(tok.lemma.isEmpty ? tok.w : tok.lemma)
                return knownKeys.contains(lemmaKey) || tok.freq >= minFreqCutoff
            }.map { TextNormalizer.searchKey($0.w) }
        )
        let knownCount = rawWords.filter { w in
            w.count <= 2 || stopWords.contains(w) || knownKeys.contains(w) || knownTokenWords.contains(w)
        }.count
        return min(100, max(0, Int((Double(knownCount) / Double(rawWords.count) * 100.0).rounded())))
    }
}

@MainActor
enum GradedReaderPersonalRowsAdmission {
    static func permits(ownerCurrent: Bool, publicReadOnly: Bool, context: ModelContext,
                        cards: [FlashcardProgress], chunks: [ChunkCardRecord],
                        progress: [GradedStoryProgressRecord]) -> Bool {
        guard ownerCurrent, !publicReadOnly else { return false }
        return TodayQueryRowsAdmission.allCurrent(cards, context: context) &&
            TodayQueryRowsAdmission.allCurrent(chunks, context: context) &&
            TodayQueryRowsAdmission.allCurrent(progress, context: context)
    }
}

@MainActor
struct GradedReaderView: View {
    var launchReceipt: GradedReaderLaunchReceipt? = nil
    var publicLaunchReceipt: GradedReaderPublicLaunchReceipt? = nil
    var publicMountAdmission: (@MainActor () -> Bool)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.savedWordProfileOrigin) private var narrationMountedOrigin
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query private var chunkCards: [ChunkCardRecord]
    @Query private var storyProgress: [GradedStoryProgressRecord]

    @State private var stories: [GradedStory] = []
    @State private var levelFilter: String = "ALL"
    @State private var selectedStory: GradedStory?
    @State private var phraseMode = false
    @State private var spanStart: Int?
    @State private var spanEnd: Int?
    @State private var showSpeechNotes = false
    @State private var selectedAnswers: [String: Int] = [:]
    @State private var quizSubmitted = false
    @State private var quizScore = 0
    @State private var quizAnswerRevision = UUID()
    @State private var quizWriteOutcome: GradedReaderWriteOutcome?
    @State private var quizUnconfirmedStories: Set<[UInt8]> = []
    @State private var phraseSelectionGeneration = UUID()
    @State private var phraseWriteUnconfirmed = false
    @State private var statusBannerConfirmed = false
    @State private var lookupTarget: ReadingTarget?
    @State private var statusBanner: String?
    @State private var oversizedLookupNotice = false
    @State private var storyNarrator: AVSpeechSynthesizer?
    @State private var narrationToken = UUID()
    @State private var cachedNarrationVoice: AVSpeechSynthesisVoice?
    @State private var cachedNarrationVoiceLoaded = false
    @State private var cachedNarrationVoiceLoading = false
    @State private var narrationVisit: UUID?
    @State private var catalogVisit: UUID?
    @State private var catalogLoad = GradedReaderCatalogLoadState()
    private var narrationCatalogConfirmed: Bool { catalogLoad.phase == .ready }
    @State private var lookupOwnerLatched = false
    @State private var mountedStoryOwner: WordGameLaunchOrigin?
    @State private var mountedLaunchReceipt: GradedReaderLaunchReceipt?
    @State private var mountedPublicReceipt: GradedReaderPublicLaunchReceipt?
    @State private var publicRouteLatched = false
    @ScaledMetric(relativeTo: .body) private var publicProseSize: CGFloat = 18
    @State private var gradedReaderVisible = false
    @State private var lookupStoryVisit = UUID()
    @State private var lookupGeneration = UUID()
    @State private var lookupSource: GradedStoryLookupSource?

    private var narrationOwner: WordGameLaunchOrigin? {
        WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: narrationMountedOrigin)
    }

    private var publicRouteRequested: Bool { publicRouteLatched || publicLaunchReceipt != nil }

    private var currentCatalogScope: GradedReaderCatalogScope? {
        guard gradedReaderVisible, scenePhase == .active, UIApplication.shared.applicationState == .active,
              let catalogVisit, !publicRouteRequested || canShowOwnedStoryState else { return nil }
        let owner = narrationOwner
        return .init(visit: catalogVisit, registeredLaunch: launchReceipt, publicLaunch: publicLaunchReceipt,
            mountedRegistered: mountedLaunchReceipt, mountedPublic: mountedPublicReceipt,
            owner: owner, ownerProfileBytes: owner.map { Array($0.owner.profileID.utf8) },
            repositoryID: repository.map { ObjectIdentifier($0) }, publicReadOnly: publicRouteRequested)
    }

    private var canShowOwnedStoryState: Bool {
        if publicRouteRequested {
            guard let publicLaunchReceipt else { return false }
            // Public text/local quiz only; never show ambient learner state or
            // adopt a different owner if the original local mount was replaced.
            return launchReceipt == nil && mountedPublicReceipt == publicLaunchReceipt &&
                publicLaunchReceipt.admits(owner: narrationOwner, repositoryID: repository.map { ObjectIdentifier($0) })
        }
        guard let mountedStoryOwner else { return true } // existing public unsaved reading/quiz
        return WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: narrationMountedOrigin)
            == mountedStoryOwner.owner
    }

    private func mountedStoryCurrent() -> Bool {
        gradedReaderVisible && scenePhase == .active && UIApplication.shared.applicationState == .active &&
            mountedStoryOwner != nil && narrationOwner == mountedStoryOwner
    }

    private func lookupAuthorityCurrent() -> Bool {
        guard mountedStoryCurrent(), let receipt = mountedLaunchReceipt, let mountedStoryOwner,
              receipt == launchReceipt, receipt.owner == mountedStoryOwner,
              receipt.admits(owner: narrationOwner, repositoryID: repository.map { ObjectIdentifier($0) })
        else { return false }
        return narrationCatalogConfirmed && settings.studyMode == mountedStoryOwner.mode &&
            mountedStoryOwner.mode.partner == .english
    }

    private func exactCurrentStory(_ story: GradedStory) -> Bool {
        guard let selectedStory, selectedStory.id.utf8.elementsEqual(story.id.utf8),
              selectedStory.text.utf8.elementsEqual(story.text.utf8) else { return false }
        let matches = stories.filter { $0.id.utf8.elementsEqual(story.id.utf8) }
        return matches.count == 1 && matches.first?.text.utf8.elementsEqual(story.text.utf8) == true
    }

    private func currentWordLookupAuthority() -> GradedStoryWordLookupAuthority? {
        if publicRouteRequested {
            return .publicGuest(original: publicLaunchReceipt, mounted: mountedPublicReceipt,
                registeredLaunchAbsent: launchReceipt == nil && mountedLaunchReceipt == nil && mountedStoryOwner == nil,
                owner: narrationOwner, repositoryID: repository.map { ObjectIdentifier($0) },
                mode: settings.studyMode, foreground: gradedReaderVisible && scenePhase == .active &&
                    UIApplication.shared.applicationState == .active, catalogConfirmed: narrationCatalogConfirmed)
        }
        guard lookupAuthorityCurrent(), let receipt = mountedLaunchReceipt else { return nil }
        return .init(launchID: receipt.id, owner: receipt.owner, repositoryID: receipt.repositoryID,
                     publicReadOnly: false)
    }

    private func gradedLookupCurrent(_ source: GradedStoryLookupSource) -> Bool {
        guard let authority = currentWordLookupAuthority(), lookupSource == source, let story = selectedStory,
              exactCurrentStory(story), let lookupTarget else { return false }
        return source.matches(launchID: authority.launchID, owner: narrationOwner,
            storyVisit: lookupStoryVisit, generation: lookupGeneration,
            storyID: story.id, prose: story.text, word: lookupTarget.word,
            repositoryID: repository.map { ObjectIdentifier($0) }, mode: settings.studyMode,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
            phraseMode: phraseMode, publicReadOnly: authority.publicReadOnly)
    }

    private func retireGradedLookup(rotateStory: Bool = false) {
        if rotateStory { lookupStoryVisit = UUID() }
        lookupGeneration = UUID()
        oversizedLookupNotice = false
        lookupSource = nil
        lookupTarget = nil
    }

    private func narrationOrigin(for story: GradedStory) -> GradedStoryNarrationOrigin? {
        guard narrationCatalogConfirmed, mountedStoryCurrent(), let owner = mountedStoryOwner,
              let visit = narrationVisit,
              lookupTarget == nil, let selectedStory,
              selectedStory.id.utf8.elementsEqual(story.id.utf8),
              selectedStory.text.utf8.elementsEqual(story.text.utf8),
              stories.contains(where: {
                  $0.id.utf8.elementsEqual(story.id.utf8) && $0.text.utf8.elementsEqual(story.text.utf8)
              }) else { return nil }
        return .init(owner: owner, visit: visit, storyID: Array(story.id.utf8), prose: Array(story.text.utf8))
    }

    private func retireStoryNarrationVisit() {
        stopStoryNarration()
        if narrationVisit != nil { narrationVisit = UUID() }
    }

    private func personalStoryStateCurrent() -> Bool {
        guard !publicRouteRequested, mountedStoryCurrent(), let owner = mountedStoryOwner,
              let observed = narrationOwner, let narrationMountedOrigin,
              owner.owner.profileID.utf8.elementsEqual(observed.owner.profileID.utf8),
              narrationMountedOrigin.profileID.utf8.elementsEqual(owner.owner.profileID.utf8),
              owner.mode.partner == .english, settings.admitsMountedProfileAuthority(owner.owner) else { return false }
        return GradedReaderPersonalRowsAdmission.permits(ownerCurrent: true, publicReadOnly: false,
            context: modelContext, cards: flashcards, chunks: chunkCards, progress: storyProgress)
    }

    private func progressByStory(from rows: [GradedStoryProgressRecord]) -> [String: GradedStoryProgressRecord] {
        Dictionary(grouping: rows, by: \.storyId).compactMapValues { matches in
            matches.count == 1 ? matches.first : nil
        }
    }

    private func rankedStories(knownKeys: Set<String>?) -> [(story: GradedStory, knownPct: Int?, isIdeal: Bool)] {
        guard let knownKeys else {
            return stories.sorted { $0.id < $1.id }.map { (story: $0, knownPct: nil, isIdeal: false) }
        }
        let floorRank = settings.diagnosticVocabFloorRank
        let mapped = stories.map { story in
            let pct = KnownCoverageCalculator.estimateCoverage(story: story, knownKeys: knownKeys, vocabFloorRank: floorRank)
            return (story: story, knownPct: pct, isIdeal: (95...98).contains(pct))
        }
        return mapped.sorted { lhs, rhs in
            if lhs.isIdeal != rhs.isIdeal { return lhs.isIdeal && !rhs.isIdeal }
            let dL = abs(lhs.knownPct - 96)
            let dR = abs(rhs.knownPct - 96)
            if dL != dR { return dL < dR }
            return lhs.story.id < rhs.story.id
        }.map { (story: $0.story, knownPct: Optional($0.knownPct), isIdeal: $0.isIdeal) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if publicRouteRequested && !canShowOwnedStoryState {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                                           systemImage: "exclamationmark.triangle")
                } else if let story = selectedStory {
                    storyDetailView(story)
                } else {
                    switch catalogLoad.phase {
                    case .ready:
                        storyListView
                    case .idle, .loading:
                        ProgressView()
                            .accessibilityLabel(Text(AppLanguage.localized("Graded Stories")))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .unavailable(let ticket):
                        let renderedScope = currentCatalogScope
                        VStack(spacing: 12) {
                            ContentUnavailableView(AppLanguage.localized("Could not load graded stories."),
                                systemImage: "books.vertical")
                            Button(AppLanguage.localized("Retry")) {
                                startCatalogLoad(retry: ticket, renderedRetryScope: renderedScope)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(renderedScope == nil)
                        }
                    }
                }
            }
            .background(AppTheme.background)
            .navigationTitle(publicRouteRequested && !canShowOwnedStoryState
                             ? AppLanguage.localized("Graded Stories")
                             : selectedStory?.title ?? AppLanguage.localized("Graded Stories"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedStory != nil && (!publicRouteRequested || canShowOwnedStoryState) {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Catalog") {
                            retireStoryNarrationVisit()
                            retireGradedLookup(rotateStory: true)
                            selectedStory = nil
                            if !publicRouteRequested { SpeechSpeaker.shared.stop() }
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            stopStoryNarration()
                            narrationVisit = nil
                            gradedReaderVisible = false
                            catalogVisit = nil
                            retireGradedLookup(rotateStory: true)
                            dismiss()
                        }
                    }
                }
            }
            .sheet(item: $lookupTarget, onDismiss: { retireGradedLookup() }) { target in
                if let source = lookupSource, gradedLookupCurrent(source) {
                    QuickLookupSheetView(query: target.word, readerMode: source.mode,
                        readerSourceLanguage: .english, readerParentCurrent: { gradedLookupCurrent(source) },
                        readerExpectedOwner: source.owner.owner, readerPublicReadOnly: source.publicReadOnly) { _ in }
                        .id(source.generation)
                } else {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                }
            }
            .onAppear {
                gradedReaderVisible = true
                if !lookupOwnerLatched {
                    lookupOwnerLatched = true
                    let observed = narrationOwner
                    if let publicReceipt = publicLaunchReceipt {
                        publicRouteLatched = true
                        if launchReceipt == nil, scenePhase == .active, UIApplication.shared.applicationState == .active,
                           publicReceipt.admits(owner: observed, repositoryID: repository.map { ObjectIdentifier($0) }),
                           publicMountAdmission?() == true {
                            mountedPublicReceipt = publicReceipt
                        }
                        // Never set mountedStoryOwner or mountedLaunchReceipt for
                        // this route: no personal counts, narration or writes; word lookup has its own receipt.
                    } else if let receipt = launchReceipt {
                        if receipt.admits(owner: observed, repositoryID: repository.map { ObjectIdentifier($0) }) {
                            mountedStoryOwner = receipt.owner
                            mountedLaunchReceipt = receipt
                        }
                    } else {
                        // Legacy public catalog/narration can use its mounted
                        // owner; no allowance-consuming lookup can mint a launch.
                        mountedStoryOwner = observed
                    }
                }
                narrationVisit = UUID()
                loadNarrationVoiceIfNeeded()
                resumeCatalogVisit()
            }
            .onChange(of: narrationOwner) { _, observed in
                if let publicReceipt = mountedPublicReceipt, publicReceipt.owner != observed {
                    mountedPublicReceipt = nil
                }
                retireStoryNarrationVisit()
                retireGradedLookup(rotateStory: true)
                // Unknown authority masks earlier UI state. Confirmed physical
                // replacement discards local answers and selection, never persisted rows.
                if let mountedStoryOwner, let observed, observed.owner != mountedStoryOwner.owner {
                    spanStart = nil
                    spanEnd = nil
                    phraseSelectionGeneration = UUID()
                    selectedAnswers = [:]
                    quizAnswerRevision = UUID()
                    quizSubmitted = false
                    quizScore = 0
                    quizWriteOutcome = nil
                    statusBanner = nil
                    statusBannerConfirmed = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                catalogVisit = nil
                retireStoryNarrationVisit()
                retireGradedLookup(rotateStory: true)
            }
            .onChange(of: scenePhase) { _, phase in
                retireStoryNarrationVisit()
                retireGradedLookup(rotateStory: true)
                if phase == .active { resumeCatalogVisit() }
                else { catalogVisit = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                resumeCatalogVisit()
            }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, observed in
                if let publicReceipt = mountedPublicReceipt, publicReceipt.repositoryID != observed {
                    mountedPublicReceipt = nil
                }
                retireGradedLookup(rotateStory: true)
            }
            .onChange(of: publicLaunchReceipt) { _, observed in
                if mountedPublicReceipt != observed { mountedPublicReceipt = nil }
            }
            .onChange(of: lookupTarget?.id) { _, _ in retireStoryNarrationVisit() }
            .onDisappear {
                stopStoryNarration()
                narrationVisit = nil
                gradedReaderVisible = false
                catalogVisit = nil
                retireGradedLookup(rotateStory: true)
            }
        }
    }

    private var storyListView: some View {
        // Admit the mounted rows before reading any personal facts, then
        // materialize each projection once for this complete render.
        let personal = personalStoryStateCurrent()
        let keys: Set<String>? = personal ? KnownCoverageCalculator.knownKeys(from: flashcards) : nil
        let progress = personal ? progressByStory(from: storyProgress) : [:]
        let ranked = rankedStories(knownKeys: keys)
        let filtered = levelFilter == "ALL"
            ? ranked
            : ranked.filter { $0.story.level.caseInsensitiveCompare(levelFilter) == .orderedSame }

        return ScrollView {
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["ALL", "A1", "A2", "B1", "B2", "C1"], id: \.self) { lvl in
                            Button {
                                levelFilter = lvl
                            } label: {
                                Text(lvl == "ALL" ? AppLanguage.localized("All (\(stories.count))") : lvl)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(levelFilter == lvl ? AppTheme.accent : AppTheme.card, in: Capsule())
                                    .foregroundStyle(levelFilter == lvl ? .white : AppTheme.textPrimary)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }

                if !publicRouteRequested, !personal, mountedStoryOwner != nil {
                    Text(AppLanguage.localized("Saved data unavailable"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if personal, !chunkCards.isEmpty {
                    AppCard(cornerRadius: 14, backgroundColor: AppTheme.accentSoft.opacity(0.45)) {
                        HStack {
                            Text("Mined FSRS Phrase Chunks")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            PosBadge(label: "\(chunkCards.count) saved")
                        }
                        .padding(12)
                    }
                }

                ForEach(filtered, id: \.story.id) { item in
                    let story = item.story
                    let prog = progress[story.id]

                    Button {
                        if publicRouteRequested {
                            guard canShowOwnedStoryState, gradedReaderVisible, scenePhase == .active,
                                  UIApplication.shared.applicationState == .active,
                                  stories.filter({ $0.id.utf8.elementsEqual(story.id.utf8) }).count == 1,
                                  stories.contains(where: { $0.id.utf8.elementsEqual(story.id.utf8) &&
                                      $0.text.utf8.elementsEqual(story.text.utf8) }) else { return }
                        }
                        phraseMode = false
                        spanStart = nil
                        spanEnd = nil
                        showSpeechNotes = false
                        selectedAnswers = [:]
                        quizAnswerRevision = UUID()
                        quizSubmitted = false
                        quizWriteOutcome = nil
                        quizScore = 0
                        phraseSelectionGeneration = UUID()
                        statusBanner = nil
                        statusBannerConfirmed = false
                        retireStoryNarrationVisit()
                        retireGradedLookup(rotateStory: true)
                        selectedStory = story
                    } label: {
                        AppCard(cornerRadius: 16, borderColor: item.isIdeal ? Color.green.opacity(0.45) : AppTheme.border) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    PosBadge(label: story.level)
                                    PosBadge(label: story.genre)
                                    if personal && item.isIdeal {
                                        Text("Ideal i+1 Match")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.green.opacity(0.15), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                    Spacer()
                                    if let knownPct = item.knownPct {
                                        Text("\(knownPct)% known")
                                            .font(.caption.bold())
                                            .foregroundStyle(knownPct >= 95 ? .green : AppTheme.accent)
                                    }
                                }

                                Text(story.title)
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)

                                Text(story.text)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                HStack {
                                    Text("\(story.wordCount) words · \(story.questions.count) Qs")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Spacer()
                                    if let prog, prog.completed, prog.storyId.utf8.elementsEqual(story.id.utf8),
                                       (0...100).contains(prog.comprehensionScore) {
                                        Text("✓ \(prog.comprehensionScore)%")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                    .buttonStyle(.adaptivePlain)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private func storyDetailView(_ story: GradedStory) -> some View {
        let renderedOrigin = narrationOrigin(for: story)
        let renderedLookupOwner = mountedStoryOwner
        let renderedLookupLaunch = mountedLaunchReceipt
        let renderedLookupVisit = lookupStoryVisit
        let renderedLookupGeneration = lookupGeneration
        let renderedLookupMode = settings.studyMode
        let renderedWordAuthority = currentWordLookupAuthority()
        let canLookup = renderedWordAuthority != nil && exactCurrentStory(story)
        let hasNarrationInput = !publicRouteRequested &&
            bundledNarrationText(for: story, voice: cachedNarrationVoice) != nil
        let canListen = hasNarrationInput && renderedOrigin != nil
        let phraseResult: GradedPhraseSelection.CaptureResult = canShowOwnedStoryState
            ? GradedPhraseSelection.captureResult(storyID: story.id, prose: story.text, start: spanStart, end: spanEnd)
            : .unavailable
        let phraseSelection: GradedPhraseSelection? = {
            if case .admitted(let value) = phraseResult { return value }
            return nil
        }()
        let renderedPhraseGeneration = phraseSelectionGeneration
        let renderedQuizRevision = quizAnswerRevision
        let renderedAnswers = selectedAnswers
        let quizEvidence = GradedQuizEvidence.calculate(questions: story.questions, answers: renderedAnswers)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            PosBadge(label: story.level)
                            PosBadge(label: story.genre)
                            PosBadge(label: "\(story.wordCount)w")
                            Spacer()
                            if hasNarrationInput {
                                Button {
                                    guard let renderedOrigin,
                                          narrationOrigin(for: story) == renderedOrigin,
                                          let voice = cachedNarrationVoice,
                                          let text = bundledNarrationText(for: story, voice: voice) else { return }
                                    stopStoryNarration()
                                    // An explicit story request supersedes older word/lookup audio.
                                    SpeechSpeaker.shared.stop()
                                    SentenceAudioPlayer.shared.stop()
                                    let token = UUID()
                                    narrationToken = token
                                    let speechRate = settings.avSpeechRate
                                    let voiceBox = GradedNarrationVoiceBox(voice: voice)
                                    AudioSessionCoordinator.shared.activate(
                                        category: .playback,
                                        mode: .spokenAudio,
                                        options: [.mixWithOthers, .duckOthers]
                                    ) { error in
                                        guard error == nil,
                                              narrationToken == token,
                                              narrationOrigin(for: story) == renderedOrigin,
                                              let resolvedVoice = voiceBox.voice else { return }
                                        let narrator = AVSpeechSynthesizer()
                                        let utterance = AVSpeechUtterance(string: text)
                                        utterance.voice = resolvedVoice
                                        utterance.rate = speechRate
                                        storyNarrator = narrator
                                        narrator.speak(utterance)
                                    }
                                } label: {
                                    Label("Listen", systemImage: "play.circle.fill")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .disabled(!canListen)
                            }
                        }

                        if !publicRouteRequested && cachedNarrationVoiceLoaded && !hasNarrationInput {
                            Label(AppLanguage.localized("Story audio unavailable"), systemImage: "speaker.slash")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }

                        if canLookup && oversizedLookupNotice {
                            Text(AppLanguage.localized("Please check a shorter passage."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        }
                        if publicRouteRequested && canLookup {
                            ReaderAllowanceLabel()
                            Text(AppLanguage.localized("Tap Word Lookup"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        if !publicRouteRequested {
                            if !phraseMode {
                                if canLookup { ReaderAllowanceLabel() }
                                else {
                                    Text(AppLanguage.localized("Dictionary lookup unavailable."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            Picker("Tap Mode", selection: Binding(get: { phraseMode }, set: { value in
                                if phraseMode != value {
                                    retireGradedLookup(rotateStory: true)
                                    spanStart = nil
                                    spanEnd = nil
                                    phraseSelectionGeneration = UUID()
                                }
                                phraseMode = value
                            })) {
                                Text("Tap Word Lookup").tag(false)
                                Text("Mine Phrase (2–5w)").tag(true)
                            }
                            .pickerStyle(.segmented)

                            if phraseMode {
                                if case .oversized = phraseResult {
                                    Text(AppLanguage.localized("Please check a shorter passage."))
                                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                                }
                                Text(phraseSelection.map { AppLanguage.localized("Selected: \"\($0.phrase)\"") } ??
                                    AppLanguage.localized("Tap the first word, then the last word (2–5 words)."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.accent)
                                if let phraseSelection, canLookup && !phraseWriteUnconfirmed {
                                    Button {
                                        savePhraseChunk(phraseSelection, story: story, owner: renderedLookupOwner,
                                            launch: renderedLookupLaunch, visit: renderedLookupVisit,
                                            generation: renderedPhraseGeneration)
                                    } label: {
                                        Label("Save Phrase to FSRS", systemImage: "bookmark.fill")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                } else if phraseWriteUnconfirmed {
                                    Text(AppLanguage.localized("Could not confirm saved practice. Close and reopen the round."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.error)
                                } else if !canLookup {
                                    Text(AppLanguage.localized("Could not save this practice"))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }

                            if canShowOwnedStoryState, let statusBanner {
                                Text(statusBanner)
                                    .font(.caption.bold())
                                    .foregroundStyle(statusBannerConfirmed ? .green : AppTheme.error)
                            }
                        }
                    }
                    .padding(14)
                }

                AppCard(cornerRadius: 18) {
                    if publicRouteRequested && !canLookup {
                        Text(story.text)
                            .font(.system(size: publicProseSize * settings.fontScale.multiplier, design: .serif))
                            .foregroundStyle(AppTheme.textPrimary)
                            .lineSpacing(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                    } else {
                        BookProseTextView(
                            rawText: story.text,
                            spanStart: canShowOwnedStoryState ? spanStart : nil,
                            spanEnd: canShowOwnedStoryState ? spanEnd : nil,
                            fontScale: settings.fontScale.multiplier,
                            tapScope: .init(owner: renderedWordAuthority?.owner,
                                repositoryID: renderedWordAuthority?.repositoryID, visit: renderedLookupVisit,
                                generation: renderedLookupGeneration, mode: renderedLookupMode, sourceLanguage: .english,
                                phraseGeneration: renderedPhraseGeneration, publicReadOnly: renderedWordAuthority?.publicReadOnly == true),
                            onOversizedTokenTap: {
                                guard lookupTarget == nil, let authority = renderedWordAuthority,
                                      authority == currentWordLookupAuthority(), gradedReaderVisible,
                                      scenePhase == .active, UIApplication.shared.applicationState == .active,
                                      renderedLookupVisit == lookupStoryVisit, renderedLookupGeneration == lookupGeneration,
                                      renderedLookupMode == settings.studyMode,
                                      exactCurrentStory(story) else { return }
                                if phraseMode {
                                    guard !publicRouteRequested, canShowOwnedStoryState,
                                          renderedPhraseGeneration == phraseSelectionGeneration else { return }
                                    spanStart = nil
                                    spanEnd = nil
                                    phraseSelectionGeneration = UUID()
                                }
                                oversizedLookupNotice = true
                            },
                            onTokenTap: { idx, raw in
                                guard ReaderRawInputBudget.admits(raw) else { return }
                                if phraseMode {
                                    guard !publicRouteRequested, canShowOwnedStoryState, gradedReaderVisible, scenePhase == .active, UIApplication.shared.applicationState == .active,
                                          renderedLookupVisit == lookupStoryVisit, renderedPhraseGeneration == phraseSelectionGeneration,
                                          exactCurrentStory(story), GradedPhraseSelection.tokenMatches(prose: story.text, index: idx, raw: raw)
                                    else { return }
                                    phraseSelectionGeneration = UUID()
                                    oversizedLookupNotice = false
                                    if !phraseWriteUnconfirmed { statusBanner = nil; statusBannerConfirmed = false }
                                    if spanStart == nil || spanEnd != nil {
                                        spanStart = idx
                                        spanEnd = nil
                                    } else if let s = spanStart {
                                        let lo = min(s, idx)
                                        let hi = min(max(s, idx), lo + 4)
                                        spanStart = lo
                                        spanEnd = hi
                                    }
                                } else {
                                    let lookup = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                                    guard !lookup.isEmpty, lookupTarget == nil,
                                          let authority = renderedWordAuthority, authority == currentWordLookupAuthority(),
                                          renderedLookupVisit == lookupStoryVisit, renderedLookupGeneration == lookupGeneration,
                                          renderedLookupMode == settings.studyMode,
                                          exactCurrentStory(story), !phraseMode,
                                          GradedPhraseSelection.tokenMatches(prose: story.text, index: idx, raw: raw) else { return }
                                    oversizedLookupNotice = false
                                    retireStoryNarrationVisit() // existing stop-before-lookup behavior
                                    let generation = UUID()
                                    lookupGeneration = generation
                                    lookupSource = GradedStoryLookupSource(launchID: authority.launchID, owner: authority.owner,
                                        storyVisit: renderedLookupVisit, generation: generation,
                                        storyID: Array(story.id.utf8), prose: Array(story.text.utf8), word: Array(lookup.utf8),
                                        repositoryID: authority.repositoryID, mode: renderedLookupMode,
                                        publicReadOnly: authority.publicReadOnly)
                                    lookupTarget = ReadingTarget(word: lookup)
                                }
                            }
                        )
                        .padding(18)
                    }
                }

                if !story.connectedSpeechNotes.isEmpty {
                    DisclosureGroup("Why did it sound like that?", isExpanded: $showSpeechNotes) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(story.connectedSpeechNotes, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14))
                }

                if !story.questions.isEmpty && !canShowOwnedStoryState {
                    Text(AppLanguage.localized("Could not save this practice"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                } else if !story.questions.isEmpty {
                    Text("Comprehension Check")
                        .font(.headline)

                    ForEach(Array(story.questions.enumerated()), id: \.element.id) { qIdx, q in
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(qIdx + 1). \(q.prompt)")
                                    .font(.subheadline.weight(.semibold))
                                ForEach(Array(q.options.enumerated()), id: \.offset) { oIdx, opt in
                                    let picked = selectedAnswers[q.id] == oIdx
                                    Button {
                                        guard canShowOwnedStoryState, !quizSubmitted, renderedLookupVisit == lookupStoryVisit,
                                              gradedReaderVisible, scenePhase == .active, UIApplication.shared.applicationState == .active,
                                              exactCurrentQuizStory(story), q.options.indices.contains(oIdx) else { return }
                                        selectedAnswers[q.id] = oIdx
                                        quizAnswerRevision = UUID()
                                    } label: {
                                        HStack {
                                            Image(systemName: picked ? "largecircle.fill.circle" : "circle")
                                                .foregroundStyle(picked ? AppTheme.accent : AppTheme.textSecondary)
                                            Text(opt)
                                                .font(.subheadline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            Spacer()
                                        }
                                        .padding(.vertical, 3)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                                if quizSubmitted {
                                    let ok = selectedAnswers[q.id] == q.answerIndex
                                    Text(ok ? "✓ \(q.explanation)" : AppLanguage.localized("Answer: \(q.options[safe: q.answerIndex] ?? "") — \(q.explanation)"))
                                        .font(.caption)
                                        .foregroundStyle(ok ? .green : .orange)
                                }
                            }
                            .padding(14)
                        }
                    }

                    if quizSubmitted {
                        AppCard(backgroundColor: quizWriteOutcome?.confirmed == true ? Color.green.opacity(0.12) : AppTheme.cardSubtle) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(String(format: AppLanguage.localized("Comprehension Score: %lld%%"), Int64(quizScore)))
                                    .font(.headline)
                                if publicRouteRequested {
                                    Text(AppLanguage.localized("Local comprehension feedback. No progress saved."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                } else if quizWriteOutcome?.confirmed == true {
                                    Label(AppLanguage.localized("Saved"), systemImage: "checkmark.seal.fill")
                                        .foregroundStyle(.green)
                                } else {
                                    Text(AppLanguage.localized(quizWriteOutcome == .unconfirmed
                                        ? "Could not confirm saved practice. Close and reopen the round." : "Could not save this practice"))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.error)
                                }
                            }
                            .padding(14)
                        }
                    } else {
                        Button {
                            guard let quizEvidence else { return }
                            submitQuiz(story: story, evidence: quizEvidence, answers: renderedAnswers,
                                owner: renderedLookupOwner, launch: renderedLookupLaunch, visit: renderedLookupVisit,
                                revision: renderedQuizRevision)
                        } label: {
                            Text(AppLanguage.localized("Check Answers"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(quizEvidence == nil)
                    }
                }
            }
            .padding()
        }
        .onDisappear {
            retireStoryNarrationVisit()
            if !publicRouteRequested { SpeechSpeaker.shared.stop() }
        }
    }

    nonisolated private static func narrationVoice() -> AVSpeechSynthesisVoice? {
        // Query this device's inventory; Apple's custom provider voices are exposed as enhanced.
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                GradedStoryNarrationInput.permitsVoice(
                    language: $0.language,
                    isDefaultQuality: $0.quality == .default,
                    hasSpecialTraits: !$0.voiceTraits.isEmpty
                )
            }
            .min { $0.identifier < $1.identifier }
    }

    private func loadNarrationVoiceIfNeeded() {
        // The public read-only catalogue has no Listen action or narration.
        guard !publicRouteRequested, !cachedNarrationVoiceLoaded, !cachedNarrationVoiceLoading else { return }
        cachedNarrationVoiceLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let box = GradedNarrationVoiceBox(voice: Self.narrationVoice())
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    cachedNarrationVoiceLoading = false
                    guard !publicRouteRequested else { return }
                    cachedNarrationVoice = box.voice
                    cachedNarrationVoiceLoaded = true
                }
            }
        }
    }

    private func bundledNarrationText(for story: GradedStory, voice: AVSpeechSynthesisVoice?) -> String? {
        guard narrationCatalogConfirmed, stories.contains(where: {
            $0.id.utf8.elementsEqual(story.id.utf8) && $0.text.utf8.elementsEqual(story.text.utf8)
        }) else { return nil }
        return GradedStoryNarrationInput.completeText(story.text, voiceAvailable: voice != nil)
    }

    private func stopStoryNarration() {
        narrationToken = UUID()
        _ = storyNarrator?.stopSpeaking(at: .immediate)
        storyNarrator = nil
    }

    private func exactCurrentQuizStory(_ story: GradedStory) -> Bool {
        guard exactCurrentStory(story), let selectedStory else { return false }
        let matches = stories.filter { $0.id.utf8.elementsEqual(story.id.utf8) }
        return matches.count == 1 &&
            GradedQuizEvidence.sameQuestions(selectedStory.questions, story.questions) &&
            matches.first.map { GradedQuizEvidence.sameQuestions($0.questions, story.questions) } == true
    }

    private func savePhraseChunk(_ selection: GradedPhraseSelection, story: GradedStory,
                                 owner: WordGameLaunchOrigin?, launch: GradedReaderLaunchReceipt?,
                                 visit: UUID, generation: UUID) {
        guard !phraseWriteUnconfirmed else { return }
        func current() -> Bool {
            lookupAuthorityCurrent() && owner == mountedStoryOwner && launch == mountedLaunchReceipt &&
                visit == lookupStoryVisit && generation == phraseSelectionGeneration && phraseMode &&
                lookupTarget == nil && exactCurrentStory(story) &&
                GradedPhraseSelection.capture(storyID: story.id, prose: story.text, start: spanStart, end: spanEnd) == selection
        }
        guard current() else { return }
        let outcome = GradedReaderOwnedStorage.savePhrase(selection, in: modelContext.container, current: current)
        if outcome == .unconfirmed { phraseWriteUnconfirmed = true }
        guard current() else { return }
        statusBannerConfirmed = outcome.confirmed
        if outcome.confirmed {
            statusBanner = AppLanguage.localized("Saved phrase practice")
            spanStart = nil
            spanEnd = nil
            phraseSelectionGeneration = UUID()
        } else {
            statusBanner = AppLanguage.localized(outcome == .unconfirmed
                ? "Could not confirm saved practice. Close and reopen the round." : "Could not save this practice")
        }
    }

    private func submitQuiz(story: GradedStory, evidence: GradedQuizEvidence, answers: [String: Int],
                            owner: WordGameLaunchOrigin?, launch: GradedReaderLaunchReceipt?,
                            visit: UUID, revision: UUID) {
        guard canShowOwnedStoryState, !quizSubmitted, gradedReaderVisible, scenePhase == .active,
              UIApplication.shared.applicationState == .active, visit == lookupStoryVisit,
              revision == quizAnswerRevision, selectedAnswers == answers, exactCurrentQuizStory(story),
              GradedQuizEvidence.calculate(questions: story.questions, answers: answers) == evidence else { return }
        // Local educational feedback is valid without persistence. Never
        // equate a score on screen with a saved completion.
        quizScore = evidence.score
        quizSubmitted = true
        if publicRouteRequested {
            quizWriteOutcome = nil
            return
        }
        let storyKey = Array(story.id.utf8)
        quizWriteOutcome = .unavailable
        if quizUnconfirmedStories.contains(storyKey) {
            quizWriteOutcome = .unconfirmed
            return
        }
        func current() -> Bool {
            lookupAuthorityCurrent() && owner == mountedStoryOwner && launch == mountedLaunchReceipt &&
                visit == lookupStoryVisit && revision == quizAnswerRevision && selectedAnswers == answers &&
                quizSubmitted && lookupTarget == nil && exactCurrentQuizStory(story)
        }
        guard current() else { return } // public reading/quiz remains useful offline
        let outcome = GradedReaderOwnedStorage.saveQuiz(storyID: story.id, questions: story.questions,
            answers: answers, in: modelContext.container, current: current)
        if outcome == .unconfirmed { quizUnconfirmedStories.insert(storyKey) }
        if current() { quizWriteOutcome = outcome }
    }

    nonisolated private static func readBundledStories() -> [GradedStory]? {
        guard let url = Bundle.main.url(forResource: "graded_readers", withExtension: "json"),
              url.isFileURL, let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(GradedReadersEnvelope.self, from: data),
              !env.stories.isEmpty else { return nil }
        return env.stories
    }

    private func resumeCatalogVisit() {
        catalogVisit = GradedReaderCatalogLoadState.reconciledVisit(catalogVisit,
            visible: gradedReaderVisible,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
            eligible: !publicRouteRequested || canShowOwnedStoryState)
        if catalogVisit != nil { startCatalogLoad() }
    }

    private func startCatalogLoad(retry: UUID? = nil, renderedRetryScope: GradedReaderCatalogScope? = nil) {
        guard let attempt = catalogLoad.begin(scope: currentCatalogScope, retry: retry,
            renderedRetryScope: renderedRetryScope) else { return }
        retireStoryNarrationVisit()
        retireGradedLookup(rotateStory: true)
        let id = attempt.id
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.readBundledStories()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch catalogLoad.finish(id: id, currentScope: currentCatalogScope, loaded: loaded != nil) {
                    case .confirmed:
                        if let loaded { stories = loaded }
                    case .retired:
                        // The physical slot was released. A different current
                        // eligible route may now perform one read; failures
                        // of its own active attempt still require explicit Retry.
                        startCatalogLoad()
                    case .ignored, .unavailable:
                        break
                    }
                }
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
