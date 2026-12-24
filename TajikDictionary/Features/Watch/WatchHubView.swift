import SwiftData
import SwiftUI
import UIKit

/// A route is frozen at the original Watch control, with the exact mounted
/// learner/store/mode and one visit. A delayed dismissal cannot adopt another.
struct WatchHubRoute: Equatable {
    let owner: WordGameLaunchOrigin
    let visit: UUID
    let repositoryID: ObjectIdentifier?
    let segment: WatchHubView.WatchSegment

    init(owner: WordGameLaunchOrigin, visit: UUID, repositoryID: ObjectIdentifier?,
         segment: WatchHubView.WatchSegment = .videos) {
        self.owner = owner
        self.visit = visit
        self.repositoryID = repositoryID
        self.segment = segment
    }
}

/// An outstanding presentation owns its dismissal even after retirement.
/// No new series, lesson, or companion can claim that slot until it drains.
struct WatchPresentationOccupancy {
    let series: Bool
    let media: Bool
    let companion: Bool

    var vacant: Bool { !series && !media && !companion }
    var permitsSeriesSelection: Bool { series && !media && !companion }
}

struct WatchLessonLaunchReceipt: Identifiable, Equatable {
    let id: UUID
    let route: WatchHubRoute
    let lesson: MediaLesson
    let schemaVersion: Int
    let pilotVersion: [UInt8]
    let audioOnly: Bool

    // Swift String equality permits canonical equivalents. Preserve exact
    // wire text as well as typed fields, including all cue/question inputs.
    private static func wireStrings(_ lesson: MediaLesson) -> [[UInt8]] {
        var fields = [lesson.id, lesson.seriesId, lesson.kind, lesson.title,
                      lesson.objective, lesson.cefrLevel, lesson.hlsUrl ?? "", lesson.audioOnlyUrl ?? ""]
        for cue in lesson.cues {
            fields.append(cue.text)
            fields.append(contentsOf: cue.tokens.map(\.word))
        }
        for question in lesson.questions {
            fields.append(contentsOf: [question.id, question.skillFocus, question.questionType,
                                       question.prompt, question.explanation ?? ""])
            fields.append(contentsOf: question.options ?? [])
            switch question.answer {
            case .text(let text): fields.append(text)
            case .bool: break
            case .choices(let choices): fields.append(contentsOf: choices)
            }
        }
        return fields.map { Array($0.utf8) }
    }

    static func sameLesson(_ lhs: MediaLesson, _ rhs: MediaLesson) -> Bool {
        lhs == rhs && wireStrings(lhs) == wireStrings(rhs)
    }

    func admits(owner: WordGameLaunchOrigin?, catalog: MediaCatalogSeed?) -> Bool {
        guard route.owner == owner, let catalog, schemaVersion == catalog.schemaVersion,
              pilotVersion == Array(catalog.pilotVersion.utf8) else { return false }
        let matches = catalog.lessons.filter { $0.id.utf8.elementsEqual(lesson.id.utf8) }
        return matches.count == 1 && Self.sameLesson(lesson, matches[0])
    }
}

private struct WatchLessonLaunchReceiptKey: EnvironmentKey {
    static let defaultValue: WatchLessonLaunchReceipt? = nil
}

extension EnvironmentValues {
    var watchLessonLaunchReceipt: WatchLessonLaunchReceipt? {
        get { self[WatchLessonLaunchReceiptKey.self] }
        set { self[WatchLessonLaunchReceiptKey.self] = newValue }
    }
}

/// A transferred presentation remains pending until its actual initial mount.
struct WatchInitialMountGate: Equatable {
    enum Phase: Equatable { case pending, mounted, retired }
    let id: UUID
    private(set) var phase: Phase = .pending

    mutating func admit(id: UUID, current: Bool) -> Bool {
        guard self.id == id, phase == .pending else { return false }
        guard current else { phase = .retired; return false }
        phase = .mounted
        return true
    }

    mutating func retirePending() {
        if phase == .pending { phase = .retired }
    }

    func permits(id: UUID, current: Bool, foreground: Bool) -> Bool {
        guard self.id == id, current else { return false }
        return phase == .mounted || (phase == .pending && foreground)
    }
}

private struct WatchLessonMountAdmissionKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Bool)? = nil
}

private struct WatchLessonPresentationCurrentKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Bool)? = nil
}

extension EnvironmentValues {
    var watchLessonMountAdmission: (@MainActor () -> Bool)? {
        get { self[WatchLessonMountAdmissionKey.self] }
        set { self[WatchLessonMountAdmissionKey.self] = newValue }
    }

    var watchLessonPresentationCurrent: (@MainActor () -> Bool)? {
        get { self[WatchLessonPresentationCurrentKey.self] }
        set { self[WatchLessonPresentationCurrentKey.self] = newValue }
    }
}

/// Do not construct the companion child until its real presentation mounts
/// and the exact original pending lease is acknowledged.
private struct WatchCompanionMount<Content: View>: View {
    let admit: @MainActor () -> Bool
    let current: @MainActor () -> Bool
    let close: () -> Void
    let content: () -> Content
    @State private var attempted = false
    @State private var admitted = false

    init(admit: @escaping @MainActor () -> Bool, current: @escaping @MainActor () -> Bool,
         close: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.admit = admit
        self.current = current
        self.close = close
        self.content = content
    }

    var body: some View {
        Group {
            if admitted && current() {
                content()
            } else if attempted {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                Button(AppLanguage.localized("Close"), action: close)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            if !attempted {
                attempted = true
                admitted = admit()
            }
        }
    }
}

private struct WatchSeriesPresentation: Identifiable {
    let id = UUID()
    let series: MediaSeries
    let route: WatchHubRoute
}

struct WatchHubView: View {
    var onOpenYou: () -> Void = {}

    enum WatchSegment: String, CaseIterable, Identifiable {
        case videos, listen, read
        var id: String { rawValue }
        var title: String {
            switch self {
            case .videos: return AppLanguage.localized("Videos")
            case .listen: return AppLanguage.localized("Listen")
            case .read: return AppLanguage.localized("Read")
            }
        }
    }

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.scenePhase) private var scenePhase
    @State private var segment: WatchSegment = .videos
    @State private var showListening = false
    @State private var showSentenceDictation = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var companionRoute: WatchHubRoute?
    @State private var companionMountGate: WatchInitialMountGate?
    @State private var gradedLaunchReceipt: GradedReaderLaunchReceipt?
    @State private var selectedSeries: WatchSeriesPresentation?
    @State private var seriesDismissalLease: UUID?
    @State private var pendingLesson: WatchLessonLaunchReceipt?
    @State private var activeLesson: WatchLessonLaunchReceipt?
    @State private var mediaMountGate: WatchInitialMountGate?
    @State private var isAudioOnlyMode = false
    @State private var visible = false
    @State private var mountedRoute: WatchHubRoute?

    private var currentOwner: WordGameLaunchOrigin? {
        guard let origin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              let registry = QualifiedStorePathAdmission.registeredIdentities(settings.qualifiedStoreRegistrationObservation()),
              registry.active.id.utf8.elementsEqual(origin.owner.profileID.utf8),
              registry.active.role == origin.owner.kind.rawValue,
              registry.active.createdAtMs == origin.owner.createdAtMs else { return nil }
        return origin
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var activeRoute: WatchHubRoute? {
        guard visible, foreground, let route = mountedRoute, route.owner == currentOwner,
              route.segment == segment,
              route.repositoryID == repository.map({ ObjectIdentifier($0) }) else { return nil }
        return route
    }

    private func retirePendingPresentations() {
        mediaMountGate?.retirePending()
        companionMountGate?.retirePending()
    }

    private func renewRoute() {
        retirePendingPresentations()
        // Retire pending selection before any new physical owner/visit is admitted.
        pendingLesson = nil
        selectedSeries = nil
        guard visible, foreground, let owner = currentOwner else {
            mountedRoute = nil
            return
        }
        mountedRoute = .init(owner: owner, visit: UUID(), repositoryID: repository.map { ObjectIdentifier($0) }, segment: segment)
    }

    private func allows(_ route: WatchHubRoute?) -> Bool {
        guard let route else { return false }
        return activeRoute == route
    }

    private var occupancy: WatchPresentationOccupancy {
        .init(series: seriesDismissalLease != nil || selectedSeries != nil || pendingLesson != nil,
              media: activeLesson != nil || mediaMountGate != nil,
              companion: companionRoute != nil || companionMountGate != nil ||
                 showListening || showSentenceDictation || showReader || showGradedReader)
    }

    private func companionCurrent() -> Bool {
        guard let route = companionRoute, let gate = companionMountGate else { return false }
        let sameOwner = route.owner == currentOwner && route.repositoryID == repository.map { ObjectIdentifier($0) }
        // The original visible segment/visit is required at the first real
        // presentation. A mounted cover may legitimately hide its parent.
        let sameRoute = gate.phase == .mounted ? sameOwner : sameOwner && activeRoute == route
        return gate.permits(id: gate.id, current: sameRoute, foreground: foreground)
    }

    private func beginCompanion(_ route: WatchHubRoute) -> Bool {
        guard allows(route), occupancy.vacant else { return false }
        companionRoute = route
        companionMountGate = WatchInitialMountGate(id: UUID())
        return true
    }

    private func admitCompanionMount(_ id: UUID) -> Bool {
        guard companionMountGate?.id == id else { return false }
        let current = companionCurrent() && foreground
        return companionMountGate?.admit(id: id, current: current) == true
    }

    private func finishCompanionDismissal() {
        companionRoute = nil
        companionMountGate = nil
    }

    private func mediaPresentationCurrent(_ receipt: WatchLessonLaunchReceipt) -> Bool {
        guard activeLesson?.id == receipt.id, let gate = mediaMountGate else { return false }
        let sameOwner = receipt.route.repositoryID == repository.map { ObjectIdentifier($0) } &&
            receipt.admits(owner: currentOwner, catalog: MediaCatalogRepository.shared.loadCatalog())
        let sameRoute = gate.phase == .mounted ? sameOwner :
            sameOwner && receipt.route.segment == .videos && activeRoute == receipt.route
        return gate.permits(id: receipt.id, current: sameRoute, foreground: foreground)
    }

    private func admitMediaMount(_ receipt: WatchLessonLaunchReceipt) -> Bool {
        guard mediaMountGate?.id == receipt.id else { return false }
        let current = mediaPresentationCurrent(receipt) && foreground
        return mediaMountGate?.admit(id: receipt.id, current: current) == true
    }

    private func retireCompanionIfChanged() {
        guard let route = companionRoute, route.owner != currentOwner ||
              route.repositoryID != repository.map({ ObjectIdentifier($0) }) else { return }
        // The stale presentation still owns its dismissal latch; only its
        // dismissal callback releases it to a successor.
        showListening = false
        showSentenceDictation = false
        showReader = false
        showGradedReader = false
        gradedLaunchReceipt = nil
    }

    private func allowsLaunch(_ receipt: WatchLessonLaunchReceipt) -> Bool {
        allows(receipt.route) && receipt.admits(owner: currentOwner, catalog: MediaCatalogRepository.shared.loadCatalog())
    }

    private func beginLesson(_ lesson: MediaLesson, series: WatchSeriesPresentation) {
        guard allows(series.route), series.route.segment == .videos, selectedSeries?.id == series.id,
              seriesDismissalLease == series.id, pendingLesson == nil, occupancy.permitsSeriesSelection,
              lesson.seriesId.utf8.elementsEqual(series.series.id.utf8),
              let catalog = MediaCatalogRepository.shared.loadCatalog() else { return }
        let receipt = WatchLessonLaunchReceipt(
            id: UUID(), route: series.route, lesson: lesson,
            schemaVersion: catalog.schemaVersion, pilotVersion: Array(catalog.pilotVersion.utf8),
            audioOnly: isAudioOnlyMode
        )
        guard allowsLaunch(receipt) else { return }
        pendingLesson = receipt
        selectedSeries = nil
    }

    private func finishSeriesDismissal() {
        // No successor series can be selected until this callback drains the
        // outstanding sheet. A retired request never transfers its lesson.
        guard seriesDismissalLease != nil else { return }
        seriesDismissalLease = nil
        guard let receipt = pendingLesson else { return }
        pendingLesson = nil
        guard occupancy.vacant, receipt.route.segment == .videos, allowsLaunch(receipt) else { return }
        mediaMountGate = WatchInitialMountGate(id: receipt.id)
        activeLesson = receipt
    }

    private var seriesList: [MediaSeries] {
        MediaCatalogRepository.shared.sortedSeries()
    }

    var body: some View {
        let renderedRoute = activeRoute
        return NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: Binding(get: { segment }, set: { next in
                    guard next != segment else { return }
                    // Revoke before publishing the new segment, not in a
                    // later observer that might coalesce an away/back change.
                    retirePendingPresentations()
                    segment = next
                    renewRoute()
                })) {
                    ForEach(WatchSegment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.card)

                ScrollView {
                    VStack(spacing: 12) {
                        switch segment {
                        case .videos:
                            AppCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    let lessonCount = MediaCatalogRepository.shared.loadCatalog()?.lessons.count ?? 0
                                    Label("Guided Media Lessons (\(seriesList.count) Series · \(lessonCount) Lessons)", systemImage: "play.circle")
                                        .font(.headline)
                                    Text("Offline interactive dialogue transcripts, tap-to-lookup word cards, data-saver audio mode, and comprehension checks.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Toggle("Audio-Only Mode (Data Saver)", isOn: $isAudioOnlyMode)
                                        .font(.subheadline.bold())
                                        .tint(AppTheme.accent)
                                        .padding(.top, 4)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            ForEach(seriesList) { series in
                                let lessons = MediaCatalogRepository.shared.lessons(inSeries: series.id)
                                AppCard {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            Text(series.title)
                                                .font(.headline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            Spacer()
                                            // Catalog count only. Legacy numeric progress has no exact lesson-version proof.
                                            Text("\(lessons.count)")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(AppTheme.textSecondary)
                                            Text(series.cefrLevel)
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(AppTheme.accent)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                        }

                                        Text(series.description)
                                            .font(.subheadline)
                                            .foregroundStyle(AppTheme.textSecondary)

                                        if let firstLine = lessons.first?.cues.first?.text {
                                            HStack {
                                                Image(systemName: "captions.bubble")
                                                    .font(.caption)
                                                Text("\"\(firstLine)\"")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.textPrimary)
                                            }
                                            .padding(10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 8))
                                        }

                                        Button {
                                            guard let renderedRoute, renderedRoute.segment == .videos,
                                                  allows(renderedRoute), occupancy.vacant else { return }
                                            let presentation = WatchSeriesPresentation(series: series, route: renderedRoute)
                                            seriesDismissalLease = presentation.id
                                            selectedSeries = presentation
                                        } label: {
                                            Label("Browse Lessons (\(lessons.count))", systemImage: "play.fill")
                                                .font(.headline)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 10)
                                        }
                                        .buttonStyle(.adaptiveBorderedProminent)
                                        .disabled(renderedRoute == nil)
                                        .tint(AppTheme.accent)
                                    }
                                    .padding(16)
                                }
                            }

                        case .listen:
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(AppLanguage.localized("Hands-free Listening"), systemImage: "headphones")
                                        .font(.headline)
                                    Text(AppLanguage.localized("Spaced audio review while walking or commuting"))
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        guard let renderedRoute, renderedRoute.segment == .listen,
                                              beginCompanion(renderedRoute) else { return }
                                        showListening = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                    .disabled(renderedRoute == nil)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(settings.plusActive ? AppLanguage.localized("Sentence Dictation Drill") : AppLanguage.localized("Sentence Dictation Drill · Plus"), systemImage: "ear.and.waveform")
                                        .font(.headline)
                                    // Use the existing real, owner-fenced Listening flow. The
                                    // legacy standalone drill synthesized a missing transcript/asset.
                                    Text(AppLanguage.localized("Fill in Blank"))
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        guard let renderedRoute, renderedRoute.segment == .listen,
                                              beginCompanion(renderedRoute) else { return }
                                        showSentenceDictation = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                    .disabled(renderedRoute == nil)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        case .read:
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("Graded Readers (i+1)", systemImage: "books.vertical")
                                        .font(.headline)
                                    Text("Read CEFR stories matched to your known vocabulary and mine useful chunks into FSRS.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button("Open Graded Readers") {
                                        guard let renderedRoute, renderedRoute.segment == .read,
                                              let repoID = renderedRoute.repositoryID, beginCompanion(renderedRoute) else { return }
                                        gradedLaunchReceipt = .init(id: UUID(), owner: renderedRoute.owner,
                                                                   readerVisit: renderedRoute.visit, repositoryID: repoID)
                                        showGradedReader = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                    .disabled(renderedRoute?.repositoryID == nil)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(AppLanguage.localized("Contextual Reader"), systemImage: "book")
                                        .font(.headline)
                                    Text(AppLanguage.localized("Paste any text, tap words to save & learn"))
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        guard let renderedRoute, renderedRoute.segment == .read,
                                              beginCompanion(renderedRoute) else { return }
                                        showReader = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                    .disabled(renderedRoute == nil)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
            }
            .navigationTitle(AppLanguage.localized("Watch"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .onAppear {
                visible = true
                if mountedRoute == nil { renewRoute() }
            }
            .onDisappear {
                visible = false
                mountedRoute = nil
                pendingLesson = nil
                retirePendingPresentations()
            }
            .onChange(of: currentOwner) { _, _ in
                retireCompanionIfChanged()
                if let activeLesson, !activeLesson.admits(owner: currentOwner, catalog: MediaCatalogRepository.shared.loadCatalog()) {
                    self.activeLesson = nil
                }
                renewRoute()
            }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, observed in
                retireCompanionIfChanged()
                if let activeLesson, activeLesson.route.repositoryID != observed {
                    self.activeLesson = nil
                }
                renewRoute()
            }
            .onChange(of: scenePhase) { _, _ in renewRoute() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retirePendingPresentations()
                mountedRoute = nil
                pendingLesson = nil
                selectedSeries = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if mountedRoute == nil { renewRoute() }
            }
            .sheet(item: $selectedSeries, onDismiss: finishSeriesDismissal) { presentation in
                seriesLessonsSheet(presentation)
            }
            .fullScreenCover(item: $activeLesson, onDismiss: { mediaMountGate = nil }) { receipt in
                if mediaPresentationCurrent(receipt) {
                    MediaLessonPlayerView(lessonId: receipt.lesson.id, initialAudioOnly: receipt.audioOnly) {
                        if activeLesson?.id == receipt.id { activeLesson = nil }
                    }
                    .environment(\.watchLessonLaunchReceipt, receipt)
                    .environment(\.watchLessonMountAdmission, { admitMediaMount(receipt) })
                    .environment(\.watchLessonPresentationCurrent, { mediaPresentationCurrent(receipt) })
                    .id(receipt.id)
                } else {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                    Button(AppLanguage.localized("Close")) { activeLesson = nil }
                }
            }
            .fullScreenCover(isPresented: $showListening, onDismiss: finishCompanionDismissal) {
                if let id = companionMountGate?.id {
                    WatchCompanionMount(admit: { admitCompanionMount(id) },
                        current: { companionMountGate?.id == id && companionCurrent() },
                        close: { showListening = false }) { ListeningSessionView() }.id(id)
                }
            }
            .fullScreenCover(isPresented: $showSentenceDictation, onDismiss: finishCompanionDismissal) {
                if let id = companionMountGate?.id {
                    WatchCompanionMount(admit: { admitCompanionMount(id) },
                        current: { companionMountGate?.id == id && companionCurrent() },
                        close: { showSentenceDictation = false }) {
                        if settings.plusActive { ListeningSessionView() }
                        else { StudyLockScreen(message: "Unlock sentence dictation and listening drills.") }
                    }.id(id)
                }
            }
            .fullScreenCover(isPresented: $showReader, onDismiss: finishCompanionDismissal) {
                if let id = companionMountGate?.id {
                    WatchCompanionMount(admit: { admitCompanionMount(id) },
                        current: { companionMountGate?.id == id && companionCurrent() },
                        close: { showReader = false }) { ReaderView() }.id(id)
                }
            }
            .fullScreenCover(isPresented: $showGradedReader, onDismiss: {
                gradedLaunchReceipt = nil
                finishCompanionDismissal()
            }) {
                if let id = companionMountGate?.id {
                    WatchCompanionMount(admit: { admitCompanionMount(id) },
                        current: { companionMountGate?.id == id && companionCurrent() },
                        close: { showGradedReader = false }) {
                        if let receipt = gradedLaunchReceipt,
                           receipt.admits(owner: currentOwner, repositoryID: repository.map { ObjectIdentifier($0) }) {
                            GradedReaderView(launchReceipt: receipt).id(receipt.id)
                        } else {
                            ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                            Button(AppLanguage.localized("Close")) { showGradedReader = false }
                        }
                    }.id(id)
                }
            }
        }
    }

    @ViewBuilder
    private func seriesLessonsSheet(_ presentation: WatchSeriesPresentation) -> some View {
        let series = presentation.series
        let lessons = MediaCatalogRepository.shared.lessons(inSeries: series.id)
        return NavigationStack {
            List(lessons) { lesson in
                Button {
                    beginLesson(lesson, series: presentation)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(lesson.sequenceNo). \(lesson.title)")
                                .font(.headline)
                                .foregroundStyle(AppTheme.textPrimary)
                            Text(lesson.objective)
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                .disabled(!allows(presentation.route))
            }
            .navigationTitle(series.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { pendingLesson = nil; selectedSeries = nil }
                }
            }
        }
    }
}
