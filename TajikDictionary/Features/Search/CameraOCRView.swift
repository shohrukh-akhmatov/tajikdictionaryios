import PhotosUI
import SwiftUI
import UIKit
import Vision

private struct OcrLookupWord: Identifiable {
    let id = UUID()
    let word: String
}

struct CameraOCRView: View {
    @Environment(\.dismiss) private var dismiss
    var onPickEntryId: ((Int64) -> Void)? = nil

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var recognizedText = ""
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var selectedWord: OcrLookupWord?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    AppCard(cornerRadius: 20) {
                        VStack(spacing: 14) {
                            Image(systemName: "doc.text.viewfinder")
                                .font(.system(size: 54))
                                .foregroundStyle(AppTheme.accent)

                            Text("Select any photo or screenshot of printed text to recognize words offline using Apple Vision and tap any word to look it up.")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                                .multilineTextAlignment(.center)

                            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                Label("Choose Photo or Screenshot", systemImage: "photo.on.rectangle")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        }
                        .padding(20)
                    }

                    if isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Recognizing text on-device…")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if !recognizedText.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recognized Words (Tap to look up)")
                                .font(.headline)

                            FlowLayout(spacing: 6) {
                                let words = recognizedText
                                    .components(separatedBy: .whitespacesAndNewlines)
                                    .filter { !$0.isEmpty }
                                ForEach(words.indices, id: \.self) { idx in
                                    let raw = words[idx]
                                    let clean = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                                    Button {
                                        guard !clean.isEmpty else { return }
                                        selectedWord = OcrLookupWord(word: clean)
                                    } label: {
                                        Text(raw)
                                            .font(.body)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .background(AppTheme.background)
            .navigationTitle("Photo OCR Lookup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                selectedPhoto = nil
                Task { await runVisionOcr(item: item) }
            }
            .sheet(item: $selectedWord) { target in
                QuickLookupSheetView(query: target.word) { entryId in
                    selectedWord = nil
                    onPickEntryId?(entryId)
                    dismiss()
                }
            }
        }
    }

    @MainActor
    private func runVisionOcr(item: PhotosPickerItem) async {
        isProcessing = true
        errorMessage = nil
        recognizedText = ""
        defer { isProcessing = false }

        guard let data = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: data),
              let cgImage = uiImage.cgImage else {
            errorMessage = "Could not load the selected image."
            return
        }

        let extracted: String = await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US", "ru-RU"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { obs in
                    obs.topCandidates(1).first?.string
                }
                return lines.joined(separator: " ")
            } catch {
                return ""
            }
        }.value

        if extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "No readable text found in this photo."
        } else {
            recognizedText = extracted
        }
    }
}
