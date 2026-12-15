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
    @State private var answer = ""
    @State private var isSubmitted = false
    @State private var isCorrect = false
    @State private var showConnectedSpeech = false
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 24) {
                Button {
                    audioPlayer.play(filename: item.audioFile)
                } label: {
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.accentColor)
                }

                Button {
                    let rate: Float = audioPlayer.playbackRate == 1.0 ? 0.75 : (audioPlayer.playbackRate == 0.75 ? 1.15 : 1.0)
                    audioPlayer.setRate(rate)
                } label: {
                    Text(String(format: "%.2fx", audioPlayer.playbackRate))
                        .font(.headline.monospacedDigit())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }
            }
            .padding(.top, 40)

            let parts = item.clozeMask.components(separatedBy: "___")
            HStack(spacing: 4) {
                if let first = parts.first, !first.isEmpty {
                    Text(first).font(.title3)
                }

                TextField("____", text: $answer)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .disabled(isSubmitted)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if parts.count > 1, let last = parts.last, !last.isEmpty {
                    Text(last).font(.title3)
                }
            }

            if let tg = item.translationTg {
                Text(tg)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            TajikLettersBar(text: $answer)
                .opacity(isSubmitted ? 0 : 1)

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

            Spacer()

            if isSubmitted {
                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(isCorrect ? .green : .red)
                        Text(isCorrect ? "Correct!" : "Answer: \(item.accepted.first ?? "")")
                            .font(.headline)
                            .foregroundStyle(isCorrect ? .green : .red)
                    }
                    if !isCorrect {
                        Button("I was right") {
                            isCorrect = true
                        }
                        .font(.caption)
                        .foregroundStyle(.blue)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(isCorrect ? Color.green.opacity(0.15) : Color.red.opacity(0.15))
                .cornerRadius(12)
            } else {
                Button {
                    let ans = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    // 1-edit Levenshtein would go here, simplified for UI:
                    isCorrect = item.accepted.contains { $0.lowercased() == ans }
                    isSubmitted = true
                } label: {
                    Text("Check")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .onDisappear {
            audioPlayer.stop()
        }
        .onAppear {
            audioPlayer.play(filename: item.audioFile)
        }
    }
}
