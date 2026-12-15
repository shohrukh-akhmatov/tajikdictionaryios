import SwiftUI
import VisionKit

struct CameraOCRView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recognizedText = ""
    @State private var selectedWord: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                AppCard(cornerRadius: 20) {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 64))
                            .foregroundStyle(AppTheme.accent)

                        Text("Point camera at Tajik, English, or Russian printed text to inspect words instantly.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                }

                if !recognizedText.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recognized Text")
                            .font(.headline)

                        FlowLayout(spacing: 6) {
                            let words = recognizedText.components(separatedBy: .whitespacesAndNewlines)
                            ForEach(words.indices, id: \.self) { idx in
                                let w = words[idx]
                                Button {
                                    selectedWord = w.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
                                } label: {
                                    Text(w)
                                        .font(.body)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }

                Spacer()

                Button("Simulate Camera Capture") {
                    recognizedText = "Салом дӯсти ман! Хуш омадед ба мактаб."
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
            .navigationTitle("Camera OCR Lookup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $selectedWord) { word in
                QuickLookupSheetView(query: word) { _ in }
            }
        }
    }
}
