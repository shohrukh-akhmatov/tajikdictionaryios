import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// The Reader's explicit parent source must still be current at every result
/// and allowance mutation. This token never authorizes a saved-word write.
struct ReaderQuickLookupAdmission: Equatable {
    let id: UUID
    let query: String
    let mode: DictionaryMode
    let repositoryID: ObjectIdentifier
    let owner: WordGameMountedOwner
    var sourceLanguage: Language? = nil
    var publicReadOnly = false

    func matches(query: String, mode: DictionaryMode?, repositoryID: ObjectIdentifier?,
                 owner: WordGameMountedOwner?, parentCurrent: Bool, sourceLanguage: Language? = nil,
                 publicReadOnly: Bool = false) -> Bool {
        parentCurrent && self.publicReadOnly == publicReadOnly && self.query.utf8.elementsEqual(query.utf8) && self.mode == mode &&
            self.repositoryID == repositoryID && self.owner == owner && self.sourceLanguage == sourceLanguage
    }
}

/// Exact original root presentation, captured on a rendered warm ingress.
/// The root supplies the live check; a child may not recapture ambient owner.
struct GlobalQuickLookupRootFrame: Equatable {
    let rootVisit: UUID
    let routeGeneration: UUID
    let route: String
    let sceneID: ObjectIdentifier
    let owner: WordGameMountedOwner
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    let modeActivation: UUID
}

/// One ephemeral incoming-link receipt. No raw query is queued before the
/// same root frame is proved at ingress, and the receipt is not durable.
struct GlobalQuickLookupLaunch: Identifiable, Equatable {
    let id: UUID
    let root: GlobalQuickLookupRootFrame
    let query: String

    static func admit(query: String, rendered: GlobalQuickLookupRootFrame?,
                      observed: GlobalQuickLookupRootFrame?) -> Self? {
        guard let rendered, rendered == observed,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .init(id: UUID(), root: rendered, query: query)
    }

    func matches(_ current: Self?, observed: GlobalQuickLookupRootFrame?) -> Bool {
        guard let current else { return false }
        return current.id == id && current.root == root && root == observed &&
            current.query.utf8.elementsEqual(query.utf8)
    }

    func matchesMount(query: String, mode: DictionaryMode, modeActivation: UUID,
                      repositoryID: ObjectIdentifier?, owner: WordGameMountedOwner?,
                      parentCurrent: Bool) -> Bool {
        parentCurrent && self.query.utf8.elementsEqual(query.utf8) &&
            root.mode == mode && root.modeActivation == modeActivation &&
            root.repositoryID == repositoryID && root.owner == owner
    }
}

/// Authority for one mounted, non-Reader lookup. Mode activation and owner
/// activation distinguish away-and-back changes from the same visible values.
struct GlobalQuickLookupAdmission: Equatable {
    let visit: UUID
    let query: String
    let mode: DictionaryMode
    let modeActivation: UUID
    let repositoryID: ObjectIdentifier
    let owner: WordGameMountedOwner

    func matches(visit: UUID?, query: String, mode: DictionaryMode, modeActivation: UUID,
                 repositoryID: ObjectIdentifier?, owner: WordGameMountedOwner?,
                 foreground: Bool) -> Bool {
        foreground && self.visit == visit && self.query.utf8.elementsEqual(query.utf8) &&
            self.mode == mode && self.modeActivation == modeActivation &&
            self.repositoryID == repositoryID && self.owner == owner
    }
}

/// A rendered search preview is read-only. It is not a qualified sense
/// receipt and must never authorize a saved-row or learning-card mutation.
struct GlobalQuickLookupSelection: Equatable {
    let entryID: Int64
    let language: Language
    let headword: String
    let preview: String

    func matches(entryID: Int64, language: Language, headword: String, preview: String,
                 mode: DictionaryMode) -> Bool {
        self.entryID > 0 && self.entryID == entryID && self.language == language &&
            mode.languages.contains(language) &&
            !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            self.headword.utf8.elementsEqual(headword.utf8) &&
            self.preview.utf8.elementsEqual(preview.utf8)
    }
}

@MainActor
struct QuickLookupSheetView: View {
    let query: String
    var readerMode: DictionaryMode? = nil
    var readerSourceLanguage: Language? = nil
    // Optional, used only by the exact contextual Reader visit. The existing
    // global Quick Lookup callers do not acquire or depend on this closure.
    var readerParentCurrent: (@MainActor () -> Bool)? = nil
    var readerExpectedOwner: WordGameMountedOwner? = nil
    // Public guest uses the existing offline allowance, but no speech/purchase UI.
    var readerPublicReadOnly = false
    var globalLaunch: GlobalQuickLookupLaunch? = nil
    var globalParentCurrent: (@MainActor () -> Bool)? = nil
    let onOpenFullEntry: (Int64) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin

    @State private var owner: WordGameMountedOwner?
    @State private var saveError: EntryDetailWriteError?
    private var currentOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin)
    }

    @State private var summary = ""
    @State private var loadedQuery: String?
    @State private var blocked = false
    @State private var translationAllowanceUnavailable = false
    @State private var isLoading = true
    @State private var detail: EntryDetail?
    @State private var saved = false
    @State private var scopedRequest: ReaderQuickLookupAdmission?
    @State private var scopedAttempted = false
    @State private var scopedLoadFailed = false
    @State private var scopedSpeechGeneration = UUID()
    @State private var scopedSpeechFailed = false

    @State private var globalVisit: UUID?
    @State private var globalAttempted = false
    @State private var globalRequest: GlobalQuickLookupAdmission?
    @State private var globalSelection: GlobalQuickLookupSelection?
    @State private var globalLoadFailed = false
    @State private var globalSpeechGeneration = UUID()
    @State private var globalSpeechFailed = false

    private var globalForeground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private func originalGlobalMountCurrent(_ launch: GlobalQuickLookupLaunch) -> Bool {
        !readerScoped && readerMode == nil && globalLaunch?.id == launch.id && globalForeground &&
            launch.matchesMount(query: query, mode: settings.mode, modeActivation: settings.dictionaryModeActivation,
                repositoryID: repository.map { ObjectIdentifier($0) }, owner: currentOwner,
                parentCurrent: globalParentCurrent?() == true)
    }

    private func globalCurrent(_ request: GlobalQuickLookupAdmission) -> Bool {
        guard let launch = globalLaunch, originalGlobalMountCurrent(launch),
              launch.id == request.visit, globalRequest == request else { return false }
        return request.matches(visit: globalVisit, query: query, mode: settings.mode,
            modeActivation: settings.dictionaryModeActivation,
            repositoryID: repository.map { ObjectIdentifier($0) },
            owner: currentOwner, foreground: globalForeground)
    }

    private func globalPresentationCurrent() -> Bool {
        guard let launch = globalLaunch, originalGlobalMountCurrent(launch) else { return false }
        if let globalRequest { return globalCurrent(globalRequest) }
        return !globalAttempted
    }

    private func globalSelectionCurrent(_ selection: GlobalQuickLookupSelection,
                                        request: GlobalQuickLookupAdmission) -> Bool {
        guard globalCurrent(request), globalSelection == selection, !isLoading, !globalLoadFailed,
              let detail else { return false }
        return selection.matches(entryID: detail.entry.id, language: detail.entry.language,
            headword: detail.entry.headword, preview: summary, mode: request.mode)
    }

    private func retireGlobalLookup() {
        guard !readerScoped else { return }
        globalAttempted = true
        globalVisit = nil
        globalRequest = nil
        globalSelection = nil
        globalSpeechGeneration = UUID()
        globalSpeechFailed = false
        summary = ""
        detail = nil
        isLoading = false
    }

    private var readerScoped: Bool { readerPublicReadOnly || readerParentCurrent != nil || readerExpectedOwner != nil }

    private func scopedCurrent(_ captured: ReaderQuickLookupAdmission) -> Bool {
        readerScoped && scopedRequest == captured && readerExpectedOwner == captured.owner &&
            captured.matches(query: query, mode: readerMode, repositoryID: repository.map { ObjectIdentifier($0) },
                owner: currentOwner, parentCurrent: readerParentCurrent?() == true,
                sourceLanguage: readerSourceLanguage, publicReadOnly: readerPublicReadOnly)
    }

    private func scopedPresentationCurrent() -> Bool {
        guard readerScoped else { return true }
        guard readerParentCurrent?() == true, readerMode != nil, repository != nil,
              let readerExpectedOwner, currentOwner == readerExpectedOwner else { return false }
        if let scopedRequest { return scopedCurrent(scopedRequest) }
        return !scopedAttempted
    }

    private func retireScopedLookup() {
        guard readerScoped else { return }
        scopedRequest = nil
        scopedAttempted = true
        scopedSpeechGeneration = UUID()
        scopedSpeechFailed = false
        translationAllowanceUnavailable = false
        summary = ""
        detail = nil
        isLoading = false
        saved = false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if readerScoped && (!scopedPresentationCurrent() || scopedLoadFailed) {
                        ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                    } else if !readerScoped && (!globalPresentationCurrent() || globalLoadFailed) {
                        ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                    } else if readerScoped && translationAllowanceUnavailable {
                        ContentUnavailableView(AppLanguage.localized("Today's translation allowance is unavailable."), systemImage: "exclamationmark.triangle")
                    } else if blocked && !settings.plusActive {
                        if readerPublicReadOnly {
                            Text(AppLanguage.localized("Today’s translation limit is reached. Keep reading and try again tomorrow."))
                                .foregroundStyle(AppTheme.textSecondary)
                        } else {
                            StudyUpgrade("You’ve used today’s 20 translations. Read on for free or unlock unlimited taps.", hiddenMessage: AppLanguage.localized("Today’s translation limit is reached. Keep reading and try again tomorrow."))
                        }
                    } else if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let detail {
                        HStack {
                            LanguageTag(language: detail.entry.language)
                            Text(detail.entry.stressedHeadword ?? detail.entry.headword)
                                .font(.title2.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                            Spacer()
                            if readerScoped, !readerPublicReadOnly, let captured = scopedRequest,
                               let locale = scopedSpeechLocale(detail.entry.language),
                               AVSpeechSynthesisVoice(language: locale) != nil {
                                Button {
                                    speakScopedReader(detail, request: captured, locale: locale)
                                } label: {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .accessibilityLabel(AppLanguage.localized("Listen"))
                            } else if !readerScoped, let request = globalRequest, let selection = globalSelection,
                                      globalSelectionCurrent(selection, request: request),
                                      let locale = scopedSpeechLocale(selection.language),
                                      AVSpeechSynthesisVoice(language: locale) != nil {
                                Button {
                                    speakGlobal(selection, request: request, locale: locale)
                                } label: {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .accessibilityLabel(AppLanguage.localized("Listen"))
                            }
                        }

                        Text(summary)
                            .font(.headline)
                            .foregroundStyle(AppTheme.textSecondary)
                        if readerScoped && scopedSpeechFailed {
                            Text(AppLanguage.localized("Try again"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.error)
                        }

                        if !readerScoped && globalSpeechFailed {
                            Text(AppLanguage.localized("Try again"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.error)
                        }

                        if readerMode != nil { ReaderAllowanceLabel() }
                        if let ex = detail.examples.first {
                            let exLine = [ex.tg, ex.en, ex.ru, ex.uz].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
                            Text(exLine)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }

                        // Root's existing full-entry destination takes only a numeric
                        // ID, without this package/source/owner receipt. Keep the
                        // exact preview and local speech but no unqualified handoff.
                    } else {
                        ContentUnavailableView(AppLanguage.localized("Word not found"), systemImage: "magnifyingglass")
                    }
                }
                .padding(20)
            }
            .background(AppTheme.background)
            .navigationTitle((readerScoped ? scopedPresentationCurrent() : globalPresentationCurrent()) ? query : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) {
                        // Retire both possible request types before the sheet\u2019s dismissal transition.
                        retireScopedLookup()
                        retireGlobalLookup()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: query) {
            if readerScoped {
                await loadScopedReader()
                return
            }
            await loadGlobalLookup()
        }
        .onChange(of: currentOwner) { _, observed in
            if readerScoped {
                if let scopedRequest, !scopedCurrent(scopedRequest) {
                    retireScopedLookup()
                }
            } else if let globalRequest, globalRequest.owner != observed {
                retireGlobalLookup()
            }
        }
        .onChange(of: globalLaunch?.id) { _, _ in retireGlobalLookup() }
        .onChange(of: globalParentCurrent?() == true) { _, admitted in
            if !admitted { retireGlobalLookup() }
        }
        .onChange(of: settings.dictionaryModeActivation) { _, _ in retireGlobalLookup() }
        .onChange(of: Array(query.utf8)) { _, _ in retireGlobalLookup() }
        .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in retireGlobalLookup() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireGlobalLookup() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireGlobalLookup()
        }
        .onDisappear {
            retireScopedLookup()
            retireGlobalLookup()
        }
    }

    private func scopedSpeechLocale(_ language: Language) -> String? {
        // Never substitute a different-language voice for private Reader text.
        switch language {
        case .english: return "en-US"
        case .russian: return "ru-RU"
        case .tajik: return "tg-TJ"
        case .uzbek: return "uz-UZ"
        }
    }

    private func speakScopedReader(_ detail: EntryDetail, request: ReaderQuickLookupAdmission, locale: String) {
        guard !readerPublicReadOnly, !request.publicReadOnly else { return }
        let entryID = detail.entry.id
        let headword = detail.entry.headword
        let language = detail.entry.language
        let generation = UUID()
        func current() -> Bool {
            scopedSpeechGeneration == generation && scopedCurrent(request) && !isLoading &&
                !translationAllowanceUnavailable && (!blocked || settings.plusActive) && scopedSpeechLocale(language) == locale &&
                self.detail?.entry.id == entryID && self.detail?.entry.language == language &&
                self.detail?.entry.headword.utf8.elementsEqual(headword.utf8) == true
        }
        guard scopedCurrent(request), !isLoading, !translationAllowanceUnavailable, (!blocked || settings.plusActive),
              self.detail?.entry.id == entryID, self.detail?.entry.language == language,
              self.detail?.entry.headword.utf8.elementsEqual(headword.utf8) == true,
              scopedSpeechLocale(language) == locale, AVSpeechSynthesisVoice(language: locale) != nil else { return }
        scopedSpeechGeneration = generation
        scopedSpeechFailed = false
        // Reuse the verified Watch admission overload: it checks before
        // stopping another caller and again immediately before deferred speech.
        // A .submitted receipt is not proof of audible playback.
        SpeechSpeaker.shared.speak(headword, localeIdentifier: locale, rate: settings.avSpeechRate,
            admit: { current() }, onSubmission: { outcome in
                guard current() else { return }
                if outcome == .unavailable { scopedSpeechFailed = true }
            })
    }

    private func loadScopedReader() async {
        // A remount or .task replay cannot spend a second allowance for this
        // sheet. A new explicit word tap creates a new parent generation/view.
        guard !scopedAttempted, readerScoped else { return }
        scopedAttempted = true
        guard readerParentCurrent?() == true, let readerMode, let repository, let capturedOwner = currentOwner,
              let readerExpectedOwner, capturedOwner == readerExpectedOwner else {
            isLoading = false
            return
        }
        let captured = ReaderQuickLookupAdmission(id: UUID(), query: query, mode: readerMode,
            repositoryID: ObjectIdentifier(repository), owner: capturedOwner, sourceLanguage: readerSourceLanguage,
            publicReadOnly: readerPublicReadOnly)
        scopedRequest = captured
        owner = capturedOwner
        saved = false
        saveError = nil
        summary = ""
        detail = nil
        isLoading = true
        blocked = false
        translationAllowanceUnavailable = false
        scopedLoadFailed = false
        guard !Task.isCancelled, scopedCurrent(captured) else { return }
        do {
            let result = try await repository.readingTranslation(captured.query, mode: captured.mode, sourceLanguage: captured.sourceLanguage)
            guard !Task.isCancelled, scopedCurrent(captured) else { return }
            if let (loaded, translation) = result {
                // Retain the existing allowance semantics, but never spend on
                // behalf of a dismissed or newly mounted Reader owner.
                let allowanceDate = Date.now
                let allowed = settings.consume(.translations, now: allowanceDate)
                guard !Task.isCancelled, scopedCurrent(captured) else { return }
                blocked = !allowed
                translationAllowanceUnavailable = !allowed &&
                    settings.allowanceStorageUnavailable(.translations, now: allowanceDate)
                // An unavailable allowance is not an exhausted, successful
                // entitlement check. Do not keep a revealable detail or speech payload.
                if !translationAllowanceUnavailable {
                    summary = translation
                    detail = loaded
                }
            }
            loadedQuery = captured.query
            isLoading = false
        } catch {
            guard !Task.isCancelled, scopedCurrent(captured) else { return }
            scopedLoadFailed = true
            isLoading = false
        }
        // No favorite/card queries and no saved-word write in this Reader route.
    }

    private func loadGlobalLookup() async {
        // One mounted explicit lookup, never automatically replay an invalidated
        // route. Capture the registered context before the first suspension.
        guard !readerScoped, !globalAttempted else { return }
        globalAttempted = true
        guard let launch = globalLaunch, originalGlobalMountCurrent(launch), let repository else {
            isLoading = false
            return
        }
        // Adopt the already admitted original receipt exactly. A child mount
        // cannot mint a new visit under another owner, mode or repository.
        globalVisit = launch.id
        let request = GlobalQuickLookupAdmission(visit: launch.id, query: launch.query, mode: launch.root.mode,
            modeActivation: launch.root.modeActivation, repositoryID: launch.root.repositoryID,
            owner: launch.root.owner)
        globalRequest = request
        globalSelection = nil
        globalLoadFailed = false
        globalSpeechFailed = false
        summary = ""
        detail = nil
        blocked = false
        translationAllowanceUnavailable = false
        isLoading = true
        defer {
            if Task.isCancelled, globalRequest == request { retireGlobalLookup() }
        }
        guard !Task.isCancelled, globalCurrent(request) else { return }
        do {
            let outcome = try await repository.search(query: request.query, mode: request.mode, limit: 5)
            guard !Task.isCancelled, globalCurrent(request) else { return }
            if let first = outcome.results.first {
                let selection = GlobalQuickLookupSelection(entryID: first.id, language: first.language,
                    headword: first.headword, preview: first.preview)
                let loaded = try await repository.detail(id: first.id, mode: request.mode)
                guard !Task.isCancelled, globalCurrent(request) else { return }
                guard let loaded, selection.matches(entryID: loaded.entry.id, language: loaded.entry.language,
                          headword: loaded.entry.headword, preview: first.preview, mode: request.mode) else {
                    globalLoadFailed = true
                    isLoading = false
                    return
                }
                // Same read-only repository/mode and exact first result; this
                // is not a proof for persisting a qualified favorite or card.
                globalSelection = selection
                summary = selection.preview
                detail = loaded
            }
            isLoading = false
        } catch {
            guard !Task.isCancelled, globalCurrent(request) else { return }
            globalLoadFailed = true
            isLoading = false
        }
    }

    private func speakGlobal(_ selection: GlobalQuickLookupSelection, request: GlobalQuickLookupAdmission,
                             locale: String) {
        let generation = UUID()
        func current() -> Bool {
            globalSpeechGeneration == generation && globalSelectionCurrent(selection, request: request) &&
                scopedSpeechLocale(selection.language) == locale
        }
        guard globalSelectionCurrent(selection, request: request),
              scopedSpeechLocale(selection.language) == locale,
              AVSpeechSynthesisVoice(language: locale) != nil else { return }
        globalSpeechGeneration = generation
        globalSpeechFailed = false
        SpeechSpeaker.shared.speak(selection.headword, localeIdentifier: locale, rate: settings.avSpeechRate,
            admit: { current() }, onSubmission: { outcome in
                guard current() else { return }
                if outcome == .unavailable { globalSpeechFailed = true }
            })
    }

}
