import SwiftData
import SwiftUI

struct PlacementTestView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext

    @State private var payload: DiagnosticPayload?
    @State private var stepper: DiagnosticPlacementEngine.AdaptiveStepper?
    @State private var currentItem: DiagnosticItemKind?
    @State private var report: DiagnosticReport?

    // Launcher state
    @State private var anchor: DiagnosticAnchor = .starter
    @State private var selectedMode: DiagnosticMode = .quick
    @State private var isLauncher = true

    // Interaction state
    @State private var dualInputs: [String] = ["", "", "", "", ""]
    @State private var singleInput: String = ""
    @FocusState private var answerFocused: Bool
    @State private var showHint = false
    @State private var checkedOutcome: (isCorrect: Bool, target: String)?
    @State private var audioPlaying = false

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
                SentenceAudioPlayer.shared.stop()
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
                        .buttonStyle(.borderedProminent)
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        startTest(mode: .full)
                    } label: {
                        Text(AppLanguage.localized("Full Diagnostic (~8m)"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.horizontal)

                Button(AppLanguage.localized("Skip Test")) {
                    dismiss()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 32)
        }
    }

    private func startTest(mode: DiagnosticMode) {
        guard let p = payload else { return }
        let newStepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: mode, anchor: anchor)
        stepper = newStepper
        isLauncher = false
        advanceToNext()
    }

    private func advanceToNext() {
        guard let stepper = stepper else { return }
        singleInput = ""
        dualInputs = ["", "", "", "", ""]
        showHint = false
        checkedOutcome = nil
        SentenceAudioPlayer.shared.stop()
        audioPlaying = false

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
            skipListening: false
        )
        report = r
        settings.applyDiagnosticReport(r)
    }

    @ViewBuilder
    private func itemView(_ item: DiagnosticItemKind) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if let s = stepper {
                    ProgressView(value: Double(s.recordedResponses().count), total: Double(s.totalTargetItems))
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
                    .buttonStyle(.bordered)
                    .padding(.top)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func dualClozeView(_ data: DiagnosticDualClozeItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(data.prompt)
                .font(.title3.bold())

            ForEach(data.blanks.indices, id: \.self) { idx in
                let blank = data.blanks[idx]
                VStack(alignment: .leading) {
                    Text(blank.localizedCue(languageCode: settings.studyMode.base.tag))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    TextField("", text: $dualInputs[idx])
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($answerFocused)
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
            .buttonStyle(.borderedProminent)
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

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: false, item: .morphology(data))
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner
        }
    }

    private func vocabProbeView(_ data: DiagnosticVocabProbe) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(data.prompt)
                .font(.title3.bold())

            Text(data.localizedCue(languageCode: settings.studyMode.base.tag))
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

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: data.typoTolerance, item: .vocabProbe(data))
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)

            outcomeBanner
        }
    }

    private func listeningView(_ data: DiagnosticListeningItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button {
                    audioPlaying.toggle()
                    if audioPlaying {
                        SentenceAudioPlayer.shared.play(filename: data.audioFile) {
                            audioPlaying = false
                        }
                    } else {
                        SentenceAudioPlayer.shared.stop()
                    }
                } label: {
                    Image(systemName: audioPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Color.accentColor)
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

            Button("Check") {
                submitSingle(data.accepted, typoTolerance: true, item: .listening(data))
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)

            if checkedOutcome == nil {
                Button("Can't listen right now - skip listening") {
                    stepper?.skipListening()
                    submitSkip(item: .listening(data))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }

            outcomeBanner
        }
    }

    @ViewBuilder
    private var outcomeBanner: some View {
        if let out = checkedOutcome {
            HStack {
                Image(systemName: out.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(out.isCorrect ? .green : .orange)
                Text(out.isCorrect ? "Correct!" : "Answer: \(out.target)")
                    .font(.subheadline.bold())
                    .foregroundStyle(out.isCorrect ? .green : .orange)
                Spacer()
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
        case .vocabProbe(let x): target = x.accepted.first ?? ""
        case .listening(let x): target = x.accepted.first ?? ""
        }
        checkedOutcome = (false, target)
        stepper?.submitResponse(item: item, response: DiagnosticRecordedResponse(itemId: item.id, singleInput: ""))
        scheduleNext()
    }

    private func scheduleNext() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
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

                VStack(alignment: .leading, spacing: 12) {
                    Text("Grammar Mastery")
                        .font(.title3.bold())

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
                .padding()
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                Button("Retake Test") {
                    isLauncher = true
                    stepper = nil
                    report = nil
                }
                .buttonStyle(.bordered)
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
