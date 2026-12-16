import SwiftData
import SwiftUI

struct PlacementTestView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext

    @State private var payload: DiagnosticPayload?
    @State private var stepper: DiagnosticPlacementEngine.AdaptiveStepper?
    @State private var currentItem: DiagnosticItemKind?
    @State private var report: DiagnosticReport?

    // Launcher state
    @State private var anchor: DiagnosticAnchor = .basics
    @State private var selectedMode: DiagnosticMode = .quick
    @State private var isLauncher = true

    // Interaction state
    @State private var dualInputs: [String] = ["", "", "", "", ""]
    @State private var singleInput: String = ""
    @FocusState private var answerFocused: Bool
    @State private var showHint = false
    @State private var checkedOutcome: (isCorrect: Bool, target: String)?
    @State private var audioPlayer = BundledSentenceAudioPlayer()
    @State private var missedProbes: [DiagnosticVocabProbe] = []
    @State private var advanceTask: Task<Void, Never>?
    @State private var listeningSkipped = false

    var body: some View {
        NavigationStack {
            Group {
                if payload == nil {
                    ProgressView().task {
                        payload = try? DiagnosticLoader.loadBundled()
                    }
                } else if let report = report {
                    reportView(report)
                } else if isLauncher {
                    launcherView
                } else if let item = currentItem {
                    itemView(item)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(AppLanguage.localized("Level Test"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .onDisappear {
                advanceTask?.cancel()
                audioPlayer.stop()
            }
        }
    }

    private var launcherView: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text(AppLanguage.localized("Where are you starting from?"))
                    .font(.title2.bold())

                VStack(spacing: 12) {
                    ForEach(DiagnosticAnchor.allCases) { a in
                        Button { anchor = a } label: {
                            Text(a.label)
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .tint(anchor == a ? .accentColor : Color.secondary.opacity(0.2))
                        .foregroundStyle(anchor == a ? .white : .primary)
                    }
                }
                .padding(.horizontal)

                VStack(spacing: 16) {
                    Button {
                        startTest(mode: .quick)
                    } label: {
                        Text(AppLanguage.localized("Quick Check (~90s)"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)

                    Button {
                        startTest(mode: .full)
                    } label: {
                        Text(AppLanguage.localized("Full Diagnostic (~8m)"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                }
                .padding(.horizontal)

                Button(AppLanguage.localized("Skip Test")) {
                    dismiss()
                }
                .buttonStyle(.adaptivePlain)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 32)
        }
    }

    private func startTest(mode: DiagnosticMode) {
        guard let p = payload else { return }
        let newStepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: mode, anchor: anchor)
        stepper = newStepper
        missedProbes = []
        listeningSkipped = false
        advanceTask?.cancel()
        isLauncher = false
        advanceToNext()
    }

    private func advanceToNext() {
        guard let stepper = stepper else { return }
        advanceTask?.cancel()
        singleInput = ""
        dualInputs = ["", "", "", "", ""]
        showHint = false
        checkedOutcome = nil
        audioPlayer.stop()

        if let next = stepper.nextItem() {
            currentItem = next
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                answerFocused = true
            }
        } else {
            finishTest()
        }
    }

    private func finishTest() {
        guard let p = payload, let s = stepper else { return }
        let r = DiagnosticPlacementEngine.evaluate(
            payload: p,
            mode: s.mode,
            responses: s.recordedResponses(),
            skipListening: listeningSkipped
        )
        report = r
        settings.applyDiagnosticReport(r)

        let unitIds = Set(r.testedOutGrammarUnitIds)
        do {
            let index = try GrammarRepository().loadIndex()
            for unit in index.units where unitIds.contains(unit.id) {
                for topic in unit.topics {
                    let tId = topic.id
                    let fetchDesc = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tId })
                    if let existing = try? modelContext.fetch(fetchDesc).first {
                        existing.testedOut = true
                        existing.passed = true
                    } else {
                        let rec = GrammarTopicProgressRecord(
                            topicId: tId,
                            unitId: unit.id,
                            levelId: unit.level,
                            passed: true,
                            testedOut: true
                        )
                        modelContext.insert(rec)
                    }
                }
            }
        } catch { }
        try? modelContext.save()

        let probesToEnqueue = missedProbes
        if !probesToEnqueue.isEmpty {
            let targetMode = settings.studyMode
            Task {
                for probe in probesToEnqueue {
                    guard let word = probe.accepted.first, !word.isEmpty,
                          let outcome = try? await repository?.search(query: word, mode: targetMode, limit: 1),
                          let hit = outcome.results.first else { continue }
                    let hitId = hit.id
                    let desc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == hitId })
                    if let existing = try? modelContext.fetch(desc).first {
                        if existing.vocabState == "NEW" {
                            existing.vocabState = "LEARNING"
                        }
                    } else {
                        let rec = FlashcardProgress(
                            entryId: hit.id,
                            lang: hit.language.rawValue,
                            headword: hit.headword,
                            preview: hit.preview,
                            repetitions: 0,
                            intervalDays: 0,
                            easeFactor: 2.5,
                            nextReviewAt: .now
                        )
                        rec.vocabState = "LEARNING"
                        modelContext.insert(rec)
                    }
                }
                try? modelContext.save()
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: DiagnosticItemKind) -> some View {
        ScrollView {
            VStack(spacing: 16) {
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
                    Text("\(domainLabel) · \(item.level)")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                }

                switch item {
                case .dualCloze(let data):
                    dualClozeView(data)
                case .morphology(let data):
                    morphologyView(data)
                case .vocabProbe(let data):
                    vocabProbeView(data)
                case .listening(let data):
                    listeningView(data)
                }

                if checkedOutcome == nil {
                    Button(role: .destructive) {
                        submitSkip(item: item)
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

    private func dualClozeView(_ data: DiagnosticDualClozeItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            let numberedPrompt: String = {
                var n = 0
                var out = data.prompt
                while let range = out.range(of: "___") {
                    n += 1
                    out.replaceSubrange(range, with: "(\(n)) ____")
                }
                return out
            }()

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

                    TextField("", text: $dualInputs[idx])
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($answerFocused)
                        .submitLabel(idx == data.blanks.count - 1 ? .done : .next)
                        .onSubmit {
                            if idx == data.blanks.count - 1 {
                                submitDualCloze(data)
                            }
                        }
                }
            }

            Button("Check") {
                submitDualCloze(data)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner
        }
    }

    private func morphologyView(_ data: DiagnosticMorphologyItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(data.prompt)
                .font(.title3.bold())

            Text(data.cueEn)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TextField("", text: $singleInput)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($answerFocused)
                .onSubmit { submitSingle(data.accepted, typoTolerance: false, item: .morphology(data)) }

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                singleInput.append($0)
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: false, item: .morphology(data))
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner
        }
    }

    private func vocabProbeView(_ data: DiagnosticVocabProbe) -> some View {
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
                Button("Show Hint") { showHint = true }
                    .font(.caption)
            }

            TextField("", text: $singleInput)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($answerFocused)
                .onSubmit { submitSingle(data.accepted, typoTolerance: data.typoTolerance, item: .vocabProbe(data)) }

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                singleInput.append($0)
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: data.typoTolerance, item: .vocabProbe(data))
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner
        }
    }

    private func listeningView(_ data: DiagnosticListeningItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button {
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

            TextField("Type here...", text: $singleInput)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($answerFocused)
                .onSubmit { submitSingle(data.accepted, typoTolerance: true, item: .listening(data)) }

            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) {
                singleInput.append($0)
            }

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: true, item: .listening(data))
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .frame(maxWidth: .infinity)

            if checkedOutcome == nil {
                Button("Can't listen right now - skip listening") {
                    listeningSkipped = true
                    stepper?.skipListening()
                    submitSkip(item: .listening(data))
                }
                .buttonStyle(.adaptiveBorderless)
                .foregroundStyle(.secondary)
            }

            outcomeBanner
        }
    }

    @ViewBuilder
    private var outcomeBanner: some View {
        if let out = checkedOutcome {
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: out.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(out.isCorrect ? .green : .orange)
                    Text(out.isCorrect ? "Correct!" : "Answer: \(out.target)")
                        .font(.subheadline.bold())
                        .foregroundStyle(out.isCorrect ? .green : .orange)
                    Spacer()
                }
                if !out.isCorrect {
                    HStack {
                        Button("I was right") {
                            if let item = currentItem {
                                advanceTask?.cancel()
                                settings.submitContentFeedback(itemId: item.id, userInput: singleInput.isEmpty ? dualInputs.joined(separator: " | ") : singleInput)
                                checkedOutcome = (true, out.target)
                                scheduleNext()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.blue)
                        Spacer()
                        Button("Continue") {
                            advanceToNext()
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

    private func submitDualCloze(_ data: DiagnosticDualClozeItem) {
        guard checkedOutcome == nil else { return }
        answerFocused = false
        var allCorrect = true
        var targetStr = ""
        for idx in data.blanks.indices {
            let b = data.blanks[idx]
            let ok = DiagnosticAnswerGrader.gradeBlank(dualInputs[idx], accepted: b.accepted, typoTolerance: b.typoTolerance)
            if !ok { allCorrect = false }
            targetStr += (targetStr.isEmpty ? "" : " | ") + (b.accepted.first ?? "")
        }
        checkedOutcome = (allCorrect, targetStr)
        stepper?.submitResponse(item: .dualCloze(data), response: DiagnosticRecordedResponse(itemId: data.id, blankInputs: Array(dualInputs.prefix(data.blanks.count))))
        scheduleNext()
    }

    private func submitSingle(_ accepted: [String], typoTolerance: Bool, item: DiagnosticItemKind) {
        guard checkedOutcome == nil else { return }
        answerFocused = false
        let ok = DiagnosticAnswerGrader.gradeBlank(singleInput, accepted: accepted, typoTolerance: typoTolerance)
        if !ok, case .vocabProbe(let probe) = item {
            missedProbes.append(probe)
        }
        checkedOutcome = (ok, accepted.first ?? "")
        stepper?.submitResponse(item: item, response: DiagnosticRecordedResponse(itemId: item.id, singleInput: singleInput))
        scheduleNext()
    }

    private func submitSkip(item: DiagnosticItemKind) {
        guard checkedOutcome == nil else { return }
        answerFocused = false
        let target: String
        switch item {
        case .dualCloze(let x): target = x.blanks.compactMap(\.accepted.first).joined(separator: " | ")
        case .morphology(let x): target = x.accepted.first ?? ""
        case .vocabProbe(let x):
            target = x.accepted.first ?? ""
            missedProbes.append(x)
        case .listening(let x): target = x.accepted.first ?? ""
        }
        checkedOutcome = (false, target)
        stepper?.submitResponse(item: item, response: DiagnosticRecordedResponse(itemId: item.id, singleInput: ""))
        scheduleNext()
    }

    private func scheduleNext() {
        advanceTask?.cancel()
        advanceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            advanceToNext()
        }
    }

    @ViewBuilder
    private func reportView(_ r: DiagnosticReport) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 16) {
                    reportCard(title: "Grammar", value: r.grammarHeadline, icon: "text.book.closed")
                    reportCard(title: "Vocabulary", value: r.vocabHeadline, icon: "character.book.closed")
                    if let listen = r.listeningLevel {
                        reportCard(title: "Listening", value: listen.rawValue, icon: "headphones")
                    }
                }

                DisclosureGroup("Grammar Mastery Details (12 Fields)") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(r.fieldAssessments) { fa in
                            HStack {
                                Text(fa.field.name)
                                    .font(.subheadline)
                                Spacer()
                                Text(fa.status.rawValue)
                                    .font(.caption.bold())
                                    .foregroundStyle(fa.status == .weakPoint ? .red : (fa.status == .strong ? .green : .secondary))
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .padding()
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                Button("Retake Test") {
                    isLauncher = true
                    stepper = nil
                    report = nil
                }
                .buttonStyle(.adaptiveBordered)

                Menu("Override Level") {
                    ForEach(CefrLevel.allCases, id: \.self) { level in
                        Button(level.rawValue) {
                            settings.applyManualCefrOverride(level, modelContext: modelContext)
                            dismiss()
                        }
                    }
                }
                .font(.caption)
                .padding(.top, 8)
            }
            .padding()
        }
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