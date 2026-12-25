import ImageIO
import Observation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import Vision

/// The picker and every retained lookup belong to the originating live dictionary route.
struct PhotoOCRRouteOrigin: Equatable {
    let owner: WordGameLaunchOrigin
    let dictionaryMode: DictionaryMode
    let dictionaryModeActivation: UUID
    let repositoryID: ObjectIdentifier

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?, repository: DictionaryRepository?) -> Self? {
        guard let owner = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              let repository else { return nil }
        return .init(owner: owner, dictionaryMode: settings.mode,
                     dictionaryModeActivation: settings.dictionaryModeActivation,
                     repositoryID: ObjectIdentifier(repository))
    }

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext,
                   mountedOrigin: SavedWordProfileOrigin?, repository: DictionaryRepository?) -> Bool {
        self == Self.capture(settings: settings, context: context, mountedOrigin: mountedOrigin, repository: repository)
    }
}

struct PhotoOCRRouteReceipt: Identifiable, Equatable {
    let id = UUID()
    let origin: PhotoOCRRouteOrigin
    let parentMount: UUID

    func matches(observedOrigin: PhotoOCRRouteOrigin?, activeReceipt: Self?, currentMount: UUID?) -> Bool {
        self == activeReceipt && origin == observedOrigin && parentMount == currentMount
    }
}

struct PhotoOCRRequestOwner {
    private(set) var visit: UUID?
    private(set) var request: UUID?

    mutating func present() {
        guard visit == nil else { return }
        visit = UUID()
    }

    mutating func close() {
        visit = nil
        request = nil
    }

    mutating func select(in presentedVisit: UUID?) -> UUID? {
        guard let presentedVisit, visit == presentedVisit else { return nil }
        let token = UUID()
        request = token
        return token
    }

    func owns(_ token: UUID) -> Bool {
        visit != nil && request == token
    }

    func ownsLookup(_ token: UUID, selectionID: UUID, currentSelectionID: UUID?) -> Bool {
        owns(token) && currentSelectionID == selectionID
    }
}

struct PhotoOCRWordToken: Equatable, Sendable {
    let label: String
    let query: String

    static func extract(from text: String) -> [Self] {
        text.components(separatedBy: .whitespacesAndNewlines).compactMap { raw in
            let clean = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            // Foundation's alphanumerics also includes combining marks, which alone aren't a lookup.
            guard clean.unicodeScalars.contains(where: { scalar in
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber:
                    return true
                default:
                    return false
                }
            }) else { return nil }
            return Self(label: raw, query: clean)
        }
    }
}

/// A process-local lease covers both photo transfer and one synchronous
/// native Vision operation. Cancellation cannot release it until the actual
/// worker drains, even if the original view has already been dismissed.
@MainActor
@Observable
final class PhotoOCRWorkGate {
    static let shared = PhotoOCRWorkGate()
    private(set) var activeRequest: UUID?

    var isBusy: Bool { activeRequest != nil }

    func reserve(_ request: UUID) -> Bool {
        guard activeRequest == nil else { return false }
        activeRequest = request
        return true
    }

    func finish(_ request: UUID) {
        guard activeRequest == request else { return }
        activeRequest = nil
    }
}

/// Bound the encoded payload and source dimensions before any full image
/// decode; Vision receives a transformed bounded thumbnail, not a UIImage
/// created on the main actor. The transfer itself may still allocate its Data.
enum PhotoOCRImageBudget {
    static let maxEncodedBytes = 24 * 1_024 * 1_024
    static let maxSourceDimension = 12_000
    static let maxSourcePixels = 50_000_000
    static let maxThumbnailDimension = 3_000

    static func admitsBytes(_ count: Int) -> Bool {
        count > 0 && count <= maxEncodedBytes
    }

    static func admitsDimensions(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= maxSourceDimension &&
            height <= maxSourceDimension && width <= maxSourcePixels / height
    }

    private static func dimension(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let d = number.doubleValue
        guard d.isFinite, d >= 1, d <= Double(maxSourceDimension),
              d.rounded(.towardZero) == d else { return nil }
        return Int(d)
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard admitsBytes(data.count),
              let source = CGImageSourceCreateWithData(data as CFData,
                  [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0,
                  [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
              let width = dimension(properties[kCGImagePropertyPixelWidth]),
              let height = dimension(properties[kCGImagePropertyPixelHeight]),
              admitsDimensions(width: width, height: height)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxThumbnailDimension
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0,
              image.width <= maxThumbnailDimension, image.height <= maxThumbnailDimension
        else { return nil }
        return image
    }
}

private enum PhotoOCRResult: Sendable {
    case words([PhotoOCRWordToken])
    case noText
    case imageUnavailable
    case failed
}

private struct OcrLookupWord: Identifiable {
    let id = UUID()
    let word: String
    let request: UUID
}

@MainActor
struct CameraOCRView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.dictionaryRepository) private var repository
    let receipt: PhotoOCRRouteReceipt
    @Binding var activeReceipt: PhotoOCRRouteReceipt?
    @Binding var activeParentMount: UUID?
    var onPickEntryId: ((Int64) -> Void)? = nil

    @Environment(\.isPresented) private var isPresented
    @State private var owner = PhotoOCRRequestOwner()
    @State private var recognitionTask: Task<Void, Never>?
    private let work = PhotoOCRWorkGate.shared
    @State private var recognizedWords: [PhotoOCRWordToken] = []
    @State private var isProcessing = false
    @State private var errorMessage: LocalizedStringKey?
    @State private var selectedWord: OcrLookupWord?

    var body: some View {
        let presentedVisit = owner.visit
        let liveRoute = routeAuthorized
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    AppCard(cornerRadius: 20) {
                        VStack(spacing: 14) {
                            Image(systemName: "doc.text.viewfinder")
                                .font(.system(size: 54))
                                .foregroundStyle(AppTheme.accent)

                            Text(AppLanguage.localized("Choose a photo or screenshot. Recognition runs on this device; photos not stored locally may need a connection."))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                                .multilineTextAlignment(.center)

                            PhotosPicker(selection: Binding<PhotosPickerItem?>(
                                get: { nil },
                                set: { item in
                                    if let item { startRecognition(item, in: presentedVisit) }
                                }
                            ), matching: .images) {
                                Label("Choose Photo or Screenshot", systemImage: "photo.on.rectangle")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(!liveRoute || presentedVisit == nil || work.isBusy)
                        }
                        .padding(20)
                    }

                    if liveRoute && (isProcessing || work.isBusy) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Recognizing text on-device…")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }

                    if liveRoute, let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if liveRoute, let displayedRequest = owner.request, !recognizedWords.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recognized Words (Tap to look up)")
                                .font(.headline)

                            FlowLayout(spacing: 6) {
                                ForEach(Array(recognizedWords.enumerated()), id: \.offset) { _, word in
                                    Button {
                                        guard owns(displayedRequest) else { return }
                                        selectedWord = OcrLookupWord(word: word.query, request: displayedRequest)
                                    } label: {
                                        Text(word.label)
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
                    Button("Close") {
                        closeOwnReceipt()
                    }
                }
            }
            .onAppear {
                if routeAuthorized { owner.present() }
            }
            .onDisappear { revokePresentation() }
            .onChange(of: liveRoute) { _, live in
                if !live { closeOwnReceipt() }
            }
            .onChange(of: isPresented) { _, presented in
                if !presented { revokePresentation() }
            }
            .sheet(item: $selectedWord) { target in
                if ownsLookup(target) {
                    PhotoOCRLookupPresentation(
                        owner: $owner,
                        selectedWord: $selectedWord,
                        receipt: receipt,
                        activeReceipt: $activeReceipt,
                        activeParentMount: $activeParentMount,
                        target: target
                    ) { entryId in
                        guard entryId > 0, ownsLookup(target) else { return }
                        revokePresentation()
                        onPickEntryId?(entryId)
                    }
                }
            }
        }
    }

    @MainActor
    private var routeAuthorized: Bool {
        receipt.matches(observedOrigin: PhotoOCRRouteOrigin.capture(
            settings: settings, context: modelContext, mountedOrigin: mountedOrigin, repository: repository
        ), activeReceipt: activeReceipt, currentMount: activeParentMount)
    }

    @MainActor
    private func owns(_ token: UUID) -> Bool {
        isPresented && routeAuthorized && owner.owns(token)
    }

    @MainActor
    private func ownsLookup(_ target: OcrLookupWord) -> Bool {
        isPresented && routeAuthorized && owner.ownsLookup(
            target.request, selectionID: target.id, currentSelectionID: selectedWord?.id
        )
    }

    @MainActor
    private func closeOwnReceipt() {
        revokePresentation()
        // A retained Close from an old sheet may never dismiss a newer receipt.
        if activeReceipt == receipt, activeParentMount == receipt.parentMount {
            activeReceipt = nil
        }
    }

    @MainActor
    private func revokePresentation() {
        owner.close()
        recognitionTask?.cancel()
        recognitionTask = nil
        selectedWord = nil
        recognizedWords = []
        errorMessage = nil
        isProcessing = false
    }

    @MainActor
    private func startRecognition(_ item: PhotosPickerItem, in presentedVisit: UUID?) {
        guard !work.isBusy, isPresented, routeAuthorized,
              let token = owner.select(in: presentedVisit), work.reserve(token) else { return }
        // The binding admits the selection and the global work lease before
        // any asynchronous work is scheduled. A prior canceled native request
        // must finish draining before the user can explicitly choose again.
        selectedWord = nil
        recognizedWords = []
        errorMessage = nil
        isProcessing = true
        recognitionTask = Task { await runVisionOcr(item: item, token: token) }
    }

    @MainActor
    private func runVisionOcr(item: PhotosPickerItem, token: UUID) async {
        // Install release before the cancellation/owner guard so cancellation
        // before first execution cannot strand the process-wide work lease.
        defer {
            work.finish(token)
            if owns(token), !Task.isCancelled {
                isProcessing = false
                recognitionTask = nil
            }
        }
        guard work.activeRequest == token, owns(token), !Task.isCancelled else { return }

        let data: Data?
        do {
            data = try await item.loadTransferable(type: Data.self)
        } catch {
            guard owns(token), !Task.isCancelled else { return }
            errorMessage = "Could not load the selected image."
            return
        }
        guard owns(token), !Task.isCancelled else { return }
        guard let data, PhotoOCRImageBudget.admitsBytes(data.count) else {
            errorMessage = "Could not load the selected image."
            return
        }

        let recognition = Task.detached(priority: .userInitiated) { () -> PhotoOCRResult in
            guard !Task.isCancelled else { return .failed }
            // ImageIO metadata, thumbnail decode and all Vision work remain
            // on this single native worker. No CGImage crosses actors.
            guard let cgImage = PhotoOCRImageBudget.thumbnail(data) else { return .imageUnavailable }
            guard !Task.isCancelled else { return .failed }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US", "ru-RU"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                guard !Task.isCancelled else { return .failed }
                let lines = (request.results ?? []).compactMap { obs in
                    obs.topCandidates(1).first?.string
                }
                let words = PhotoOCRWordToken.extract(from: lines.joined(separator: " "))
                return words.isEmpty ? .noText : .words(words)
            } catch {
                return .failed
            }
        }

        let result = await withTaskCancellationHandler {
            await recognition.value
        } onCancel: {
            recognition.cancel()
        }
        guard owns(token), !Task.isCancelled else { return }
        switch result {
        case let .words(words):
            recognizedWords = words
        case .noText:
            errorMessage = "No readable text found in this photo."
        case .imageUnavailable:
            errorMessage = "Could not load the selected image."
        case .failed:
            errorMessage = "Could not recognize text in the selected image."
        }
    }
}


// The retained sheet item is only a snapshot. These bindings track the current
// parent request and selection while the sheet is mounted.
private struct PhotoOCRLookupPresentation: View {
    @Binding var owner: PhotoOCRRequestOwner
    @Binding var selectedWord: OcrLookupWord?
    let receipt: PhotoOCRRouteReceipt
    @Binding var activeReceipt: PhotoOCRRouteReceipt?
    @Binding var activeParentMount: UUID?
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.dictionaryRepository) private var repository
    let target: OcrLookupWord
    let onPick: (Int64) -> Void

    @MainActor
    private var ownsTarget: Bool {
        receipt.matches(observedOrigin: PhotoOCRRouteOrigin.capture(
            settings: settings, context: modelContext, mountedOrigin: mountedOrigin, repository: repository
        ), activeReceipt: activeReceipt, currentMount: activeParentMount)
            && owner.ownsLookup(target.request, selectionID: target.id, currentSelectionID: selectedWord?.id)
    }

    var body: some View {
        if ownsTarget {
            QuickLookupSheetView(query: target.word) { entryId in
                guard entryId > 0, ownsTarget else { return }
                onPick(entryId)
            }
            .id(target.id)
        }
    }
}
