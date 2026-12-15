import SwiftUI
import AVFoundation

struct MinimalPairItem: Identifiable {
    let id: String
    let pairA: String
    let pairB: String
    let contrastNote: String
    let audioA: String
    let audioB: String
}

struct PronunciationLabView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings

    @State private var selectedTab = 0 // 0 = Minimal Pairs, 1 = 4s Shadowing, 2 = Voice Role-Play
    @State private var audioPlayer = BundledSentenceAudioPlayer()
    @State private var isRecording = false
    @State private var recordedAudioURL: URL?
    @State private var roleplayMessages: [(role: String, text: String)] = [
        ("assistant", "Hello! Welcome to IELTS Speaking Part 1. Can you describe your hometown?")
    ]
    @State private var userVoiceInput = ""

    private let minimalPairs: [MinimalPairItem] = [
        MinimalPairItem(id: "mp1", pairA: "ship /ʃɪp/", pairB: "sheep /ʃiːp/", contrastNote: "Short /ɪ/ vs long /iː/. Don't hold the vowel in ship.", audioA: "en_sentence_1.mp3", audioB: "en_sentence_2.mp3"),
        MinimalPairItem(id: "mp2", pairA: "think /θɪŋk/", pairB: "sink /sɪŋk/", contrastNote: "Dental /θ/ (tongue between teeth) vs alveolar /s/.", audioA: "en_sentence_3.mp3", audioB: "en_sentence_4.mp3"),
        MinimalPairItem(id: "mp3", pairA: "pen /pen/", pairB: "pan /pæn/", contrastNote: "Mid vowel /e/ vs open front /æ/.", audioA: "en_sentence_5.mp3", audioB: "en_sentence_6.mp3")
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $selectedTab) {
                    Text("Minimal Pairs").tag(0)
                    Text("4s Shadowing").tag(1)
                    Text("Voice Role-Play").tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                ScrollView {
                    VStack(spacing: 20) {
                        if selectedTab == 0 {
                            minimalPairsView
                        } else if selectedTab == 1 {
                            shadowingView
                        } else {
                            voiceRolePlayView
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Pronunciation Lab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private var minimalPairsView: some View {
        VStack(spacing: 16) {
            ForEach(minimalPairs) { item in
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(item.contrastNote)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)

                        HStack(spacing: 16) {
                            Button {
                                audioPlayer.play(filename: item.audioA)
                            } label: {
                                VStack {
                                    Image(systemName: "speaker.wave.2.fill")
                                    Text(item.pairA).font(.headline)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)

                            Button {
                                audioPlayer.play(filename: item.audioB)
                            } label: {
                                VStack {
                                    Image(systemName: "speaker.wave.2.fill")
                                    Text(item.pairB).font(.headline)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private var shadowingView: some View {
        VStack(spacing: 24) {
            AppCard(cornerRadius: 20) {
                VStack(spacing: 16) {
                    Text("Native Sentence Clip")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    Text("\"Practice makes perfect when learning a new language.\"")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)

                    Button {
                        audioPlayer.play(filename: "en_sentence_2.mp3")
                    } label: {
                        Label("Listen Native (4s)", systemImage: "play.circle.fill")
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(20)
            }

            VStack(spacing: 12) {
                Text(isRecording ? "Recording your voice..." : "Tap & hold to shadow native clip")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    isRecording.toggle()
                } label: {
                    ZStack {
                        Circle()
                            .fill(isRecording ? Color.red : AppTheme.accent)
                            .frame(width: 80, height: 80)
                        Image(systemName: isRecording ? "square.fill" : "mic.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                    }
                }
            }
        }
    }

    private var voiceRolePlayView: some View {
        VStack(spacing: 16) {
            ForEach(roleplayMessages.indices, id: \.self) { idx in
                let msg = roleplayMessages[idx]
                HStack {
                    if msg.role == "user" { Spacer() }
                    Text(msg.text)
                        .font(.subheadline)
                        .padding(12)
                        .background(msg.role == "user" ? AppTheme.accent : AppTheme.cardSubtle)
                        .foregroundStyle(msg.role == "user" ? .white : AppTheme.textPrimary)
                        .cornerRadius(16)
                    if msg.role == "assistant" { Spacer() }
                }
            }

            HStack {
                TextField("Type or hold mic...", text: $userVoiceInput)
                    .textFieldStyle(.roundedBorder)

                Button("Send") {
                    guard !userVoiceInput.isEmpty else { return }
                    roleplayMessages.append(("user", userVoiceInput))
                    let sent = userVoiceInput
                    userVoiceInput = ""
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        roleplayMessages.append(("assistant", "That is very interesting! Can you elaborate on how '\(sent)' is experienced in your hometown?"))
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}
