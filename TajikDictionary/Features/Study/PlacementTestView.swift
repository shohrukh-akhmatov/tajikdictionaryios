import SwiftData
import SwiftUI

/// Admission is latched once; the mounted practice check independently
/// revalidates the same immutable receipt before any recovery or load.
struct PracticeCheckLaunchPresentation: View {
    let receipt: SettingsStore.PracticeCheckLaunchReceipt
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(\.dismiss) private var dismiss
    @State private var admitted: Bool?

    var body: some View {
        Group {
            if admitted == true {
                PlacementTestView(launch: receipt)
            } else if admitted == false {
                NavigationStack {
                    ContentUnavailableView("Practice questions unavailable", systemImage: "exclamationmark.circle",
                                           description: Text("Close this screen and try again."))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(AppLanguage.localized("Close")) { dismiss() }
                            }
                        }
                }
            } else {
                ProgressView()
            }
        }
        .onAppear {
            guard admitted == nil else { return }
            admitted = settings.isCurrentPracticeCheckLaunch(receipt, owningContext: modelContext, mountedOrigin: savedWordOrigin)
        }
    }
}

struct PlacementTestView: View {
    let launch: SettingsStore.PracticeCheckLaunchReceipt
    private struct ItemOrigin: Sendable {
        let owner: SettingsStore.PracticeCheckOrigin
        let attempt: UUID
        let item: UUID
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(SettingsStore.self) private var settings

    @State private var payload: DiagnosticPayload?
    @State private var stepper: DiagnosticPlacementEngine.AdaptiveStepper?
    @State private var currentItem: DiagnosticItemKind?
    @State private var report: DiagnosticReport?

    // Launcher state
    @State private var loadFailed = false
    @State private var mountedOwner: SettingsStore.PracticeCheckOrigin?
    @State private var mountAttempted = false
    @State private var writeFailed = false
    @State private var attemptID: UUID?
    @State private var itemReceipt = UUID()
    @State private var reportAttemptID: UUID?
    @State private var finishNeedsRetry = false
    @State private var isLauncher = true

    // Interaction state
    @State private var dualInputs: [String] = ["", "", "", "", ""]
    @State private var singleInput: String = ""
    @State private var answerFocused = false
    @State private var focusedBlank = 0
    @State private var showHint = false
    @State private var checkedOutcome: (isCorrect: Bool, target: String)?
    @State private var audioPlayer = BundledSentenceAudioPlayer()
    @State private var advanceTask: Task<Void, Never>?
    @State private var listeningSkipped = false

    var body: some View {
        let owner = settings.capturePracticeCheckOrigin(owningContext: modelContext, mountedOrigin: savedWordOrigin)
        return NavigationStack {
            Group {
                if !settings.studyMode.supportsEnglishPractice {
                    ContentUnavailableView("English practice only", systemImage: "character.book.closed",
                                           description: Text("Russian practice checks are not available yet."))
                } else if !mountAttempted {
                    ProgressView()
                } else if let owner, mountedOwner == owner {
                    mountedContent(owner: owner)
                } else {
                    ContentUnavailableView("Practice questions unavailable", systemImage: "exclamationmark.circle",
                                           description: Text("Close this screen and try again."))
                }
            }
            .task {
                guard !Task.isCancelled, !mountAttempted else { return }
                mountAttempted = true
                guard settings.isCurrentPracticeCheckLaunch(launch, owningContext: modelContext, mountedOrigin: savedWordOrigin),
                      let prepared = settings.prepareFreshPracticeCheckMount(owningContext: modelContext,
                                                                              mountedOrigin: savedWordOrigin, launch: launch),
                      !Task.isCancelled else { return }
                mountedOwner = prepared
                do {
                    let loaded = try DiagnosticLoader.loadBundled()
                    guard !Task.isCancelled, ownerIsCurrent(prepared) else { return }
                    payload = loaded
                } catch {
                    guard !Task.isCancelled, ownerIsCurrent(prepared) else { return }
                    loadFailed = true
                }
            }
            .onChange(of: owner) { _, observedOwner in
                guard mountAttempted, mountedOwner != observedOwner else { return }
                resetMountedState()
            }
            .navigationTitle("English practice check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { resetMountedState(); dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .onDisappear {
                resetMountedState()
            }
        }
    }

    @ViewBuilder
    private func mountedContent(owner: SettingsStore.PracticeCheckOrigin) -> some View {
        if loadFailed {
            ContentUnavailableView("Practice questions unavailable", systemImage: "exclamationmark.circle",
                                   description: Text("Close this screen and try again."))
        } else if payload == nil {
            ProgressView()
        } else if settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner) == nil
                    || (attemptID.map { !owns(owner: owner, attempt: $0) } ?? false) {
            ContentUnavailableView("Practice questions unavailable", systemImage: "exclamationmark.circle",
                                   description: Text("Close this screen and try again."))
        } else if let report, settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner)?.report == report,
                  reportAttemptID == nil || reportAttemptID.map({ owns(owner: owner, attempt: $0) }) == true {
            reportView(report, owner: owner, attempt: reportAttemptID, receipt: itemReceipt)
        } else if isLauncher && attemptID == nil {
            launcherView(owner: owner)
        } else if let attempt = attemptID {
            if finishNeedsRetry {
                VStack(spacing: 12) {
                    Text(AppLanguage.localized("Could not save this practice"))
                    Button("Continue") { finishTest(owner: owner, attempt: attempt) }
                        .buttonStyle(.adaptiveBorderedProminent)
                }
            } else if let item = currentItem {
                itemView(item, origin: ItemOrigin(owner: owner, attempt: attempt, item: itemReceipt))
            } else {
                ProgressView()
            }
        } else {
            ProgressView()
        }
    }

    private func resetMountedState() {
        if let attemptID { settings.endPracticeCheck(attempt: attemptID) }
        advanceTask?.cancel()
        audioPlayer.stop()
        attemptID = nil
        itemReceipt = UUID()
        stepper = nil
        currentItem = nil
        payload = nil
        report = nil
        reportAttemptID = nil
        finishNeedsRetry = false
        writeFailed = false
        answerFocused = false
        isLauncher = true
        loadFailed = false
        mountedOwner = nil
    }

    private func ownerIsCurrent(_ owner: SettingsStore.PracticeCheckOrigin) -> Bool {
        mountedOwner == owner && settings.capturePracticeCheckOrigin(owningContext: modelContext, mountedOrigin: savedWordOrigin) == owner
    }

    private func owns(owner: SettingsStore.PracticeCheckOrigin, attempt: UUID) -> Bool {
        mountedOwner == owner && attemptID == attempt
            && settings.ownsPracticeCheck(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner, attempt: attempt)
    }

    private func owns(_ origin: ItemOrigin) -> Bool {
        itemReceipt == origin.item && report == nil && !finishNeedsRetry
            && owns(owner: origin.owner, attempt: origin.attempt)
    }

    // Invoke only from event handlers. Render-time predicates stay read-only.
    // An obsolete item/attempt must never retire a newer active one.
    private func ownsAction(owner: SettingsStore.PracticeCheckOrigin, attempt: UUID) -> Bool {
        if owns(owner: owner, attempt: attempt) { return true }
        if mountedOwner == owner && attemptID == attempt {
            resetMountedState()
        }
        return false
    }

    private func ownsAction(_ origin: ItemOrigin) -> Bool {
        guard itemReceipt == origin.item, report == nil, !finishNeedsRetry else { return false }
        return ownsAction(owner: origin.owner, attempt: origin.attempt)
    }

    private func launcherIsCurrent(_ owner: SettingsStore.PracticeCheckOrigin, receipt: UUID) -> Bool {
        guard mountedOwner == owner, itemReceipt == receipt, report == nil,
              isLauncher, attemptID == nil else { return false }
        guard ownerIsCurrent(owner),
              settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner) != nil else {
            resetMountedState()
            return false
        }
        return true
    }

    private func launcherView(owner: SettingsStore.PracticeCheckOrigin) -> some View {
        let receipt = itemReceipt
        let saved = settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner)
        return ScrollView {
            VStack(spacing: 24) {
                Text("English practice check")
                    .font(.title2.bold())
                Text("Use these questions to decide what to practice next. This is not a level or exam assessment.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: 16) {
                    if writeFailed {
                        Text(AppLanguage.localized("Could not save this practice"))
                            .foregroundStyle(.secondary)
                    }
                    if let draft = saved?.draft,
                       let p = payload,
                       DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: draft) != nil {
                        Button("Resume practice check") {
                            guard launcherIsCurrent(owner, receipt: receipt),
                                  let draft = settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner)?.draft,
                                  let restored = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: draft) else { return }
                            beginTest(restored, owner: owner, persistInitialDraft: false)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                    if let previous = saved?.report {
                        Button("View last practice results") {
                            guard launcherIsCurrent(owner, receipt: receipt),
                                  settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner)?.report == previous else { return }
                            itemReceipt = UUID()
                            reportAttemptID = nil
                            report = previous
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                    Button {
                        guard launcherIsCurrent(owner, receipt: receipt) else { return }
                        startTest(mode: .quick, owner: owner)
                    } label: {
                        Text(AppLanguage.localized("Quick Check (~90s)"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)

                    Button {
                        guard launcherIsCurrent(owner, receipt: receipt) else { return }
                        startTest(mode: .full, owner: owner)
                    } label: {
                        Text("Full practice check (includes listening)")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                }
                .padding(.horizontal)

                Button(AppLanguage.localized("Skip Test")) {
                    guard launcherIsCurrent(owner, receipt: receipt) else { return }
                    resetMountedState()
                    dismiss()
                }
                .buttonStyle(.adaptivePlain)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 32)
        }
    }

    private func startTest(mode: DiagnosticMode, owner: SettingsStore.PracticeCheckOrigin) {
        guard ownerIsCurrent(owner), let p = payload else { return }
        beginTest(.init(payload: p, mode: mode), owner: owner, persistInitialDraft: true)
    }

    private func beginTest(_ newStepper: DiagnosticPlacementEngine.AdaptiveStepper,
                           owner: SettingsStore.PracticeCheckOrigin, persistInitialDraft: Bool) {
        guard ownerIsCurrent(owner), isLauncher, attemptID == nil,
              let attempt = settings.beginPracticeCheck(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner) else { return }
        if persistInitialDraft && !settings.savePractice(
            PracticeState(draft: newStepper.draft, report: settings.practiceState.report),
            owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner, attempt: attempt
        ) {
            if settings.ownsPracticeCheck(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner, attempt: attempt) {
                writeFailed = true
            }
            settings.endPracticeCheck(attempt: attempt)
            return
        }
        writeFailed = false
        attemptID = attempt
        stepper = newStepper
        report = nil
        reportAttemptID = nil
        finishNeedsRetry = false
        listeningSkipped = false
        advanceTask?.cancel()
        isLauncher = false
        advanceToNext(owner: owner, attempt: attempt)
    }

    private func advanceToNext(owner: SettingsStore.PracticeCheckOrigin, attempt: UUID) {
        guard ownsAction(owner: owner, attempt: attempt), let stepper else { return }
        advanceTask?.cancel()
        itemReceipt = UUID()
        answerFocused = false
        focusedBlank = 0
        singleInput = ""
        dualInputs = ["", "", "", "", ""]
        showHint = false
        writeFailed = false
        checkedOutcome = nil
        audioPlayer.stop()

        if let next = stepper.nextItem() {
            currentItem = next
            let origin = ItemOrigin(owner: owner, attempt: attempt, item: itemReceipt)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if ownsAction(origin) { answerFocused = true }
            }
        } else {
            currentItem = nil
            finishTest(owner: owner, attempt: attempt)
        }
    }

    private func finishTest(owner: SettingsStore.PracticeCheckOrigin, attempt: UUID) {
        guard ownsAction(owner: owner, attempt: attempt), report == nil,
              let p = payload, let s = stepper, listeningSkipped || s.nextItem() == nil else { return }
        let result = DiagnosticPlacementEngine.evaluate(
            payload: p,
            mode: s.mode,
            responses: s.recordedResponses(),
            skipListening: listeningSkipped
        )
        guard settings.savePractice(PracticeState(report: result),
                                    owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner, attempt: attempt),
              ownsAction(owner: owner, attempt: attempt) else {
            if ownsAction(owner: owner, attempt: attempt) { finishNeedsRetry = true }
            return
        }
        finishNeedsRetry = false
        writeFailed = false
        reportAttemptID = attempt
        report = result
    }

    @ViewBuilder
    private func itemView(_ item: DiagnosticItemKind, origin: ItemOrigin) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if writeFailed {
                    Text(AppLanguage.localized("Could not save this practice"))
                        .foregroundStyle(.secondary)
                }
                if let s = stepper {
                    ProgressView(value: Double(s.recordedResponses().count), total: Double(s.totalTargetItems))
                }

                HStack {
                    let domainLabel: String = {
                        switch item {
                        case .dualCloze, .morphology: return AppLanguage.localized("Grammar")
                        case .vocabProbe: return AppLanguage.localized("Vocabulary")
                        case .listening: return AppLanguage.localized("Listening")
                        }
                    }()
                    Text(domainLabel)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                }

                switch item {
                case .dualCloze(let data):
                    dualClozeView(data, origin: origin)
                case .morphology(let data):
                    morphologyView(data, origin: origin)
                case .vocabProbe(let data):
                    vocabProbeView(data, origin: origin)
                case .listening(let data):
                    listeningView(data, origin: origin)
                }

                if checkedOutcome == nil {
                    Button(role: .destructive) {
                        submitSkip(item: item, origin: origin)
                    } label: {
                        Text(AppLanguage.localized("I don't know"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .padding(.top)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func dualClozeView(_ data: DiagnosticDualClozeItem, origin: ItemOrigin) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Number only the original placeholders; the displayed underscores are not input.
            let numberedPrompt = data.prompt.components(separatedBy: "___")
                .enumerated()
                .map { index, segment in index == 0 ? segment : "(\(index)) ____" + segment }
                .joined()

            Text(numberedPrompt)
                .font(.title3.bold())

            ForEach(0..<data.blanks.count, id: \.self) { idx in
                let blank = data.blanks[idx]
                let cue = blank.localizedCue(languageCode: settings.studyMode.base.rawValue)
                let labelText = cue.isEmpty
                    ? "\(idx + 1). \(blank.role == "grammar" ? "Grammar" : "Word")"
                    : "\(idx + 1). \(cue)"
                VStack(alignment: .leading, spacing: 4) {
                    Text(labelText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)

                    NoSuggestionsTextField(placeholder: "", text: inputBinding(origin, index: idx),
                                           isEnabled: owns(origin) && checkedOutcome == nil,
                                           returnKeyType: idx == data.blanks.count - 1 ? .done : .next,
                                           focus: Binding(get: { answerFocused && focusedBlank == idx }, set: { active in
                                               guard owns(origin), checkedOutcome == nil else { return }
                                               if active { focusedBlank = idx; answerFocused = true }
                                               else if focusedBlank == idx { answerFocused = false }
                                           }), accessibilityName: labelText,
                                           allowEmptyReturn: idx != data.blanks.count - 1, onSubmit: {
                                               guard ownsAction(origin) else { return }
                                               if idx == data.blanks.count - 1 { submitDualCloze(data, origin: origin) }
                                               else { focusedBlank = idx + 1; answerFocused = true }
                                           })
                        .id(origin.item.uuidString + ":" + String(idx))
                }
            }

            Button("Check") {
                submitDualCloze(data, origin: origin)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner(origin: origin)
        }
    }

    private func morphologyView(_ data: DiagnosticMorphologyItem, origin: ItemOrigin) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(data.prompt)
                .font(.title3.bold())

            Text(data.cueEn)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            NoSuggestionsTextField(placeholder: "", text: inputBinding(origin),
                                   isEnabled: owns(origin) && checkedOutcome == nil, returnKeyType: .done,
                                   focus: Binding(get: { answerFocused }, set: { active in
                                       guard owns(origin), checkedOutcome == nil else { return }
                                       answerFocused = active
                                   }), accessibilityName: AppLanguage.localized("Answer"), onSubmit: { submitSingle(data.accepted, typoTolerance: false, item: .morphology(data), origin: origin) })
                .id(origin.item)

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                if ownsAction(origin) { singleInput.append($0) }
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: false, item: .morphology(data), origin: origin)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner(origin: origin)
        }
    }

    private func vocabProbeView(_ data: DiagnosticVocabProbe, origin: ItemOrigin) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(data.prompt)
                .font(.title3.bold())

            Text(data.localizedCue(languageCode: settings.studyMode.base.rawValue))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if showHint || (!data.firstLetterHint.isEmpty && data.collocationLocked) {
                Text(data.firstLetterHint)
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.accentColor)
            } else if !data.firstLetterHint.isEmpty {
                Button("Show Hint") { if ownsAction(origin) { showHint = true } }
                    .font(.caption)
            }

            NoSuggestionsTextField(placeholder: "", text: inputBinding(origin),
                                   isEnabled: owns(origin) && checkedOutcome == nil, returnKeyType: .done,
                                   focus: Binding(get: { answerFocused }, set: { active in
                                       guard owns(origin), checkedOutcome == nil else { return }
                                       answerFocused = active
                                   }), accessibilityName: AppLanguage.localized("Answer"), onSubmit: { submitSingle(data.accepted, typoTolerance: data.typoTolerance, item: .vocabProbe(data), origin: origin) })
                .id(origin.item)

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                if ownsAction(origin) { singleInput.append($0) }
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: data.typoTolerance, item: .vocabProbe(data), origin: origin)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner(origin: origin)
        }
    }

    private func listeningView(_ data: DiagnosticListeningItem, origin: ItemOrigin) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button {
                    guard ownsAction(origin) else { return }
                    if audioPlayer.isPlaying {
                        audioPlayer.stop()
                    } else {
                        audioPlayer.play(filename: data.audioFile)
                    }
                } label: {
                    Image(systemName: audioPlayer.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Color.accentColor)
                }

                Button {
                    guard ownsAction(origin) else { return }
                    let nextRate: Float = audioPlayer.playbackRate == 1.0 ? 0.75 : (audioPlayer.playbackRate == 0.75 ? 1.15 : 1.0)
                    audioPlayer.setRate(nextRate)
                } label: {
                    Text(String(format: "%.2fx", audioPlayer.playbackRate))
                        .font(.caption.monospacedDigit().bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }

                Text("Listen to the audio and fill the blank")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text(data.promptWithBlank)
                .font(.title3.bold())

            NoSuggestionsTextField(placeholder: "Type here...", text: inputBinding(origin),
                                   isEnabled: owns(origin) && checkedOutcome == nil, returnKeyType: .done,
                                   focus: Binding(get: { answerFocused }, set: { active in
                                       guard owns(origin), checkedOutcome == nil else { return }
                                       answerFocused = active
                                   }), accessibilityName: AppLanguage.localized("Answer"), onSubmit: { submitSingle(data.accepted, typoTolerance: false, item: .listening(data), origin: origin) })
                .id(origin.item)

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                if ownsAction(origin) { singleInput.append($0) }
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: false, item: .listening(data), origin: origin)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            if checkedOutcome == nil {
                Button("Can't listen right now - skip listening") {
                    guard ownsAction(origin), checkedOutcome == nil else { return }
                    listeningSkipped = true
                    finishTest(owner: origin.owner, attempt: origin.attempt)
                }
                .buttonStyle(.adaptiveBorderless)
                .foregroundStyle(.secondary)
            }

            outcomeBanner(origin: origin)
        }
    }

    @ViewBuilder
    private func outcomeBanner(origin: ItemOrigin) -> some View {
        if owns(origin), let out = checkedOutcome {
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: out.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(out.isCorrect ? .green : .orange)
                    Text(out.isCorrect ? AppLanguage.localized("Correct!") : AppLanguage.localized("Answer: \(out.target)"))
                        .font(.subheadline.bold())
                        .foregroundStyle(out.isCorrect ? .green : .orange)
                    Spacer()
                }
                if !out.isCorrect {
                    HStack {
                        // Answer reporting is withheld until attempt-scoped, adult-only
                        // acknowledged submission can be enforced at the transport boundary.
                        Spacer()
                        Button("Continue") {
                            guard ownsAction(origin), checkedOutcome != nil else { return }
                            advanceToNext(owner: origin.owner, attempt: origin.attempt)
                        }
                        .font(.caption.bold())
                        .buttonStyle(.adaptiveBordered)
                    }
                }
            }
            .padding()
            .background((out.isCorrect ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func inputBinding(_ origin: ItemOrigin, index: Int? = nil) -> Binding<String> {
        Binding {
            guard owns(origin) else { return "" }
            if let index { return dualInputs.indices.contains(index) ? dualInputs[index] : "" }
            return singleInput
        } set: { value in
            guard ownsAction(origin), checkedOutcome == nil else { return }
            if let index {
                guard dualInputs.indices.contains(index) else { return }
                dualInputs[index] = value
            } else { singleInput = value }
        }
    }

    private func submitDualCloze(_ data: DiagnosticDualClozeItem, origin: ItemOrigin) {
        guard ownsAction(origin), checkedOutcome == nil, data.blanks.count <= dualInputs.count else { return }
        var allCorrect = true
        var targetStr = ""
        for idx in data.blanks.indices {
            let b = data.blanks[idx]
            let ok = DiagnosticAnswerGrader.gradeBlank(dualInputs[idx], accepted: b.accepted, typoTolerance: b.typoTolerance)
            if !ok { allCorrect = false }
            targetStr += (targetStr.isEmpty ? "" : " | ") + (b.accepted.first ?? "")
        }
        submitResponse(item: .dualCloze(data),
                       response: DiagnosticRecordedResponse(itemId: data.id, blankInputs: Array(dualInputs.prefix(data.blanks.count))),
                       correct: allCorrect, target: targetStr, origin: origin)
    }

    private func submitSingle(_ accepted: [String], typoTolerance: Bool, item: DiagnosticItemKind, origin: ItemOrigin) {
        guard ownsAction(origin), checkedOutcome == nil else { return }
        let ok = DiagnosticAnswerGrader.gradeBlank(singleInput, accepted: accepted, typoTolerance: typoTolerance)
        submitResponse(item: item, response: DiagnosticRecordedResponse(itemId: item.id, singleInput: singleInput),
                       correct: ok, target: accepted.first ?? "", origin: origin)
    }

    private func submitSkip(item: DiagnosticItemKind, origin: ItemOrigin) {
        guard ownsAction(origin), checkedOutcome == nil else { return }
        let target: String
        switch item {
        case .dualCloze(let x): target = x.blanks.compactMap(\.accepted.first).joined(separator: " | ")
        case .morphology(let x): target = x.accepted.first ?? ""
        case .vocabProbe(let x): target = x.accepted.first ?? ""
        case .listening(let x): target = x.accepted.first ?? ""
        }
        submitResponse(item: item, response: DiagnosticRecordedResponse(itemId: item.id, singleInput: ""),
                       correct: false, target: target, origin: origin)
    }

    private func submitResponse(item: DiagnosticItemKind, response: DiagnosticRecordedResponse,
                                correct: Bool, target: String, origin: ItemOrigin) {
        guard ownsAction(origin), checkedOutcome == nil, currentItem?.id == item.id, let p = payload, let stepper,
              stepper.nextItem()?.id == item.id,
              let candidate = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: stepper.draft) else { return }
        let priorCount = candidate.recordedResponses().count
        candidate.submitResponse(item: item, response: response)
        guard candidate.recordedResponses().count == priorCount + 1 else { return }
        guard settings.savePractice(PracticeState(draft: candidate.draft, report: settings.practiceState.report),
                                    owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: origin.owner, attempt: origin.attempt),
              ownsAction(origin) else {
            if ownsAction(origin) { writeFailed = true }
            return
        }
        writeFailed = false
        self.stepper = candidate
        answerFocused = false
        checkedOutcome = (correct, target)
        advanceTask?.cancel()
        advanceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, ownsAction(origin), checkedOutcome != nil else { return }
            advanceToNext(owner: origin.owner, attempt: origin.attempt)
        }
    }

    @ViewBuilder
    private func reportView(_ r: DiagnosticReport, owner: SettingsStore.PracticeCheckOrigin,
                            attempt: UUID?, receipt: UUID) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("Practice results, not a proficiency level")
                    .font(.headline)
                VStack(spacing: 16) {
                    reportCard(title: AppLanguage.localized("Grammar"), value: r.grammar.localizedGuidance, icon: "text.book.closed")
                    reportCard(title: AppLanguage.localized("Vocabulary"), value: r.vocabulary.localizedGuidance, icon: "character.book.closed")
                    reportCard(title: AppLanguage.localized("Listening"), value: r.localizedListeningGuidance, icon: "headphones")
                }

                Button("Done") {
                    guard ownsReport(r, owner: owner, attempt: attempt, receipt: receipt) else { return }
                    resetMountedState()
                    dismiss()
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                Button("Retake Test") {
                    guard ownsReport(r, owner: owner, attempt: attempt, receipt: receipt) else { return }
                    if let attemptID { settings.endPracticeCheck(attempt: attemptID) }
                    advanceTask?.cancel()
                    itemReceipt = UUID()
                    attemptID = nil
                    isLauncher = true
                    writeFailed = false
                    stepper = nil
                    report = nil
                    reportAttemptID = nil
                }
                .buttonStyle(.adaptiveBordered)

            }
            .padding()
        }
    }

    private func ownsReport(_ result: DiagnosticReport, owner: SettingsStore.PracticeCheckOrigin,
                            attempt: UUID?, receipt: UUID) -> Bool {
        guard mountedOwner == owner, itemReceipt == receipt, report == result,
              reportAttemptID == attempt else { return false }
        guard ownerIsCurrent(owner),
              settings.currentPracticeCheckState(owningContext: modelContext, mountedOrigin: savedWordOrigin, origin: owner)?.report == result,
              attempt.map({ owns(owner: owner, attempt: $0) }) ?? true else {
            resetMountedState()
            return false
        }
        return true
    }

    private func reportCard(title: String, value: String, icon: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline)
            }
            Spacer()
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}