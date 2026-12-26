import SwiftUI

struct ListeningSentenceItem: Codable, Identifiable {
    var id: String
    var transcript: String
    var clozeMask: String
    var accepted: [String]
    var connectedSpeechNotes: [String]
    var translationTg: String?
    var audioFile: String
}

struct ListeningQuizView: View {
    let item: ListeningSentenceItem
    var targetLanguage: Language = .english
    var onComplete: ((Bool) -> Void)? = nil

    @State private var answer = ""
    @State private var isSubmitted = false
    @State private var isCorrect = false
    @State private var showConnectedSpeech = false
    @State private var useWordTiles = false
    @State private var selectedTiles: [String] = []
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    private var tileBank: [String] {
        let words = item.transcript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return words.sorted { $0.lowercased() < $1.lowercased() }
    }

    var body: some View {
        let quizAnchorID = "listening-quiz-input-anchor"
        ScrollViewReader { proxy in
        ScrollView {
        VStack(spacing: 20) {
            HStack(spacing: 24) {
                Button {
                    audioPlayer.play(filename: item.audioFile)
                } label: {
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(AppLanguage.localized("Play audio")))

                Button {
                    let rate: Float = audioPlayer.playbackRate == 1.0 ? 0.75 : (audioPlayer.playbackRate == 0.75 ? 1.15 : 1.0)
                    audioPlayer.setRate(rate)
                } label: {
                    Text(String(format: "%.2fx", audioPlayer.playbackRate))
                        .font(.headline.monospacedDigit())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(AppLanguage.localized("Change playback speed")))
                .accessibilityValue(Text(verbatim: String(format: "%.2fx", audioPlayer.playbackRate)))
            }
            .padding(.top, 40)

            Picker("Mode", selection: $useWordTiles) {
                Text("Fill Blank").tag(false)
                Text("Word Tiles").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: useWordTiles) { _, isTiles in
                if isTiles {
                    answer = ""
                    selectedTiles = []
                }
            }

            if useWordTiles {
                Text(selectedTiles.isEmpty ? AppLanguage.localized("Tap tiles in order") : selectedTiles.joined(separator: " "))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .padding(8)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))

                FlowLayout(spacing: 8) {
                    ForEach(tileBank.indices, id: \.self) { idx in
                        let tile = tileBank[idx]
                        Button(tile) {
                            guard !isSubmitted else { return }
                            selectedTiles.append(tile)
                            answer = selectedTiles.joined(separator: " ")
                        }
                        .font(.caption.bold())
                        .buttonStyle(.adaptiveBordered)
                    }
                }
                if !isSubmitted && !selectedTiles.isEmpty {
                    Button("Clear tiles") {
                        selectedTiles.removeAll()
                        answer = ""
                    }
                    .font(.caption)
                }
            } else {
                let parts = item.clozeMask.components(separatedBy: "___")
                FlowLayout(spacing: 4) {
                    if let first = parts.first, !first.isEmpty {
                        Text(first).font(.title3)
                    }

                    NoSuggestionsTextField(placeholder: "____", text: $answer,
                                           isEnabled: !isSubmitted, returnKeyType: .done,
                                           dismissOnReturn: true, allowEmptyReturn: true,
                                           onEditingBegan: {
                                               DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                                   withAnimation(.easeOut(duration: 0.22)) {
                                                       proxy.scrollTo(quizAnchorID, anchor: .bottom)
                                                   }
                                               }
                                           })
                        .id(item.id)
                        .frame(maxWidth: 140)
                        .disabled(isSubmitted)

                    if parts.count > 1, let last = parts.last, !last.isEmpty {
                        Text(last).font(.title3)
                    }
                }

                SpecialCharKeyboardBar(targetLanguage: targetLanguage) { token in
                    if !isSubmitted { answer.append(token) }
                }
                .opacity(isSubmitted ? 0 : 1)
            }

            if let tg = item.translationTg {
                Text(tg)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !item.connectedSpeechNotes.isEmpty {
                DisclosureGroup(isExpanded: $showConnectedSpeech) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.connectedSpeechNotes, id: \.self) { note in
                            HStack(alignment: .top) {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(.blue)
                                Text(note)
                                    .font(.caption)
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Why did it sound like that?")
                        .font(.subheadline.bold())
                }
                .padding()
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }

            if isSubmitted {
                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(isCorrect ? .green : .red)
                        Text(isCorrect ? AppLanguage.localized("Correct!") : AppLanguage.localized("Answer: \(item.accepted.first ?? "")"))
                            .font(.headline)
                            .foregroundStyle(isCorrect ? .green : .red)
                    }
                    if onComplete != nil {
                        Button("Continue") {
                            onComplete?(isCorrect)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .padding(.top, 4)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(isCorrect ? Color.green.opacity(0.15) : Color.red.opacity(0.15))
                .cornerRadius(12)
            } else {
                Button {
                    let accepted = useWordTiles ? [item.transcript] : item.accepted
                    isCorrect = DiagnosticAnswerGrader.gradeBlank(answer, accepted: accepted, typoTolerance: true)
                    isSubmitted = true
                } label: {
                    Text("Check")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
                .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Color.clear
                .frame(height: 1)
                .id(quizAnchorID)
        }
        .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollAnchorOnKeyboard(proxy: proxy, id: quizAnchorID, isActive: !useWordTiles && !isSubmitted)
        }
        .onDisappear {
            audioPlayer.stop()
        }
        .onAppear {
            audioPlayer.play(filename: item.audioFile)
        }
    }
}
