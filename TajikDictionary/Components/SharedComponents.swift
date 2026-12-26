import AVFoundation
import OSLog
import SwiftUI

private let audioLogger = Logger(subsystem: "tj.tajikdictionary", category: "Audio")

enum AppTheme {
    static let background = Color(
        light: Color(red: 0.980, green: 0.973, blue: 0.961), // #FAF8F5
        dark: Color(red: 0.071, green: 0.075, blue: 0.086)   // #121316
    )
    static let card = Color(
        light: .white,
        dark: Color(red: 0.110, green: 0.114, blue: 0.129)   // #1C1D21
    )
    static let cardSubtle = Color(
        light: Color(red: 0.953, green: 0.941, blue: 0.918), // #F3F0EA
        dark: Color(red: 0.137, green: 0.145, blue: 0.169)   // #23252B
    )
    static let textPrimary = Color(
        light: Color(red: 0.133, green: 0.141, blue: 0.165), // #22242A
        dark: Color(red: 0.945, green: 0.945, blue: 0.957)   // #F1F1F4
    )
    static let textSecondary = Color(
        light: Color(red: 0.373, green: 0.388, blue: 0.439), // #5F6370
        dark: Color(red: 0.710, green: 0.722, blue: 0.761)   // #B5B8C2
    )
    static let border = Color(
        light: Color(red: 0.847, green: 0.863, blue: 0.890), // #D8DCE3
        dark: Color(red: 0.204, green: 0.216, blue: 0.255)   // #343741
    )
    static let accent = Color(
        light: Color(red: 0.067, green: 0.412, blue: 0.557), // #11698E
        dark: Color(red: 0.486, green: 0.784, blue: 0.910)   // #7CC8E8
    )
    static let accentSoft = Color(
        light: Color(red: 0.831, green: 0.933, blue: 0.976), // #D4EEF9
        dark: Color(red: 0.039, green: 0.282, blue: 0.384)   // #0A4862
    )
    static let onAccentSoft = Color(
        light: Color(red: 0.024, green: 0.169, blue: 0.235), // #062B3C
        dark: Color(red: 0.796, green: 0.922, blue: 0.984)   // #CBEBFB
    )
    static let secondary = Color(
        light: Color(red: 0.420, green: 0.361, blue: 0.647), // #6B5CA5
        dark: Color(red: 0.788, green: 0.749, blue: 1.000)   // #C9BFFF
    )
    static let accentAmber = Color(
        light: Color(red: 0.910, green: 0.639, blue: 0.239), // #E8A33D
        dark: Color(red: 1.000, green: 0.784, blue: 0.463)   // #FFC876
    )
    static let success = Color(
        light: Color(red: 0.118, green: 0.557, blue: 0.243), // #1E8E3E
        dark: Color(red: 0.427, green: 0.835, blue: 0.549)   // #6DD58C
    )
    static let error = Color(
        light: Color(red: 0.773, green: 0.133, blue: 0.122), // #C5221F
        dark: Color(red: 1.000, green: 0.541, blue: 0.502)   // #FF8A80
    )
    static let warning = Color(
        light: Color(red: 0.604, green: 0.357, blue: 0.000), // #9A5B00
        dark: Color(red: 1.000, green: 0.725, blue: 0.361)   // #FFB95C
    )
}

private extension Color {
    init(light: Color, dark: Color) {
        self.init(UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}

struct AppCard<Content: View>: View {
    var cornerRadius: CGFloat = 18
    var backgroundColor: Color = AppTheme.card
    var borderColor: Color = AppTheme.border.opacity(0.7)
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
    }
}

struct LanguageTag: View {
    let language: Language

    var body: some View {
        Text(language.tag)
            .font(.caption2.weight(.bold))
            .foregroundStyle(language.tagColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(language.tagColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel(language.displayName)
    }
}

struct PosBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(AppTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct SectionHeader: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
            }
        }
    }
}

/// Compact flag + short-code trigger that opens a spacious language-pair sheet.
struct ModeSwitcher: View {
    @Binding var mode: DictionaryMode
    @State private var showPicker = false

    var body: some View {
        Button {
            showPicker = true
        } label: {
            triggerLabel
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppLanguage.localized("Dictionary language"))
        .accessibilityValue("\(mode.base.displayName) ⇄ \(mode.partner.displayName)")
        .sheet(isPresented: $showPicker) {
            DictionaryModePickerSheet(mode: $mode)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var triggerLabel: some View {
        let content = HStack(spacing: 4) {
            Text(verbatim: mode.base.flag)
                .font(.system(size: 13))
            Text(verbatim: mode.compactTitle)
                .font(.caption.weight(.bold))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
            Text(verbatim: mode.partner.flag)
                .font(.system(size: 13))
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(AppTheme.textSecondary)
        }
        .fixedSize(horizontal: true, vertical: true)

        if #available(iOS 26.0, *) {
            content
                .padding(.horizontal, 4)
        } else {
            content
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(AppTheme.cardSubtle, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(AppTheme.border.opacity(0.65), lineWidth: 1)
                )
        }
    }
}

private struct DictionaryModePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var mode: DictionaryMode

    private var groupedModes: [(Language, [DictionaryMode])] {
        let order: [Language] = [.tajik, .uzbek, .russian]
        return order.compactMap { base in
            let items = DictionaryMode.allCases.filter { $0.base == base }
            return items.isEmpty ? nil : (base, items)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLanguage.localized("Dictionary language"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(AppLanguage.localized("Choose your language pair"))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .padding(.bottom, 6)

                ForEach(Array(groupedModes.enumerated()), id: \.element.0) { groupIndex, group in
                    if groupIndex > 0 {
                        Divider()
                            .padding(.vertical, 2)
                    }
                    ForEach(group.1) { item in
                        let isSelected = item == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                mode = item
                            }
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text(verbatim: item.flagPair)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "\(item.base.displayName) ⇄ \(item.partner.displayName)")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                    Text(verbatim: item.title)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.border)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                            .background(
                                isSelected ? AppTheme.accentSoft.opacity(0.45) : AppTheme.card,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(
                                        isSelected ? AppTheme.accent : AppTheme.border.opacity(0.75),
                                        lineWidth: isSelected ? 1.5 : 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.base.displayName) ⇄ \(item.partner.displayName)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(AppTheme.background)
    }
}

enum KeyboardDismisser {
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    /// Closes the keyboard when the user taps empty space inside this view, without stealing
    /// button/navigation gestures or fighting push/sheet transitions, and when scrolling.
    /// Don't apply it to an ancestor of `TajikLettersBar`: tapping a letter must keep the keyboard open.
    func dismissesKeyboardOnTap() -> some View {
        contentShape(Rectangle())
            .onTapGesture { KeyboardDismisser.dismiss() }
            .scrollDismissesKeyboard(.immediately)
    }

    @MainActor
    func scrollAnchorOnKeyboard<ID: Hashable>(
        proxy: ScrollViewProxy,
        id: ID,
        scope: String,
        isActive: Bool,
        focusTrigger: String? = nil,
        anchor: UnitPoint = .bottom,
        stillCurrent: @escaping @MainActor () -> Bool
    ) -> some View {
        modifier(KeyboardAnchorScroll(proxy: proxy, id: id, scope: scope, isActive: isActive,
            focusTrigger: focusTrigger, anchor: anchor, stillCurrent: stillCurrent))
    }
}

/// A delayed visual effect belongs to one mounted view and the newest
/// request only. Retiring either must make even a late callback harmless.
struct KeyboardScrollGeneration {
    struct Ticket: Equatable {
        let visit: UUID
        let request: UUID
    }
    private var visit: UUID?
    private var latest: Ticket?
    mutating func mount() {
        visit = UUID(); latest = nil
    }
    mutating func issue() -> Ticket? {
        guard let visit else { return nil }
        let ticket = Ticket(visit: visit, request: UUID())
        latest = ticket
        return ticket
    }
    func owns(_ ticket: Ticket) -> Bool { visit == ticket.visit && latest == ticket }
    mutating func invalidate() { latest = nil }
    mutating func unmount() { visit = nil; latest = nil }
}

@MainActor
private struct KeyboardAnchorScroll<ID: Hashable>: ViewModifier {
    let proxy: ScrollViewProxy
    let id: ID
    let scope: String
    let isActive: Bool
    let focusTrigger: String?
    let anchor: UnitPoint
    let stillCurrent: @MainActor () -> Bool
    @State private var gate = KeyboardScrollGeneration()
    @State private var delayed: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onAppear { gate.mount() }
            .onDisappear { retire(); gate.unmount() }
            .onChange(of: scope) { _, _ in retire() }
            .onChange(of: isActive) { _, active in if !active { retire() } }
            .onChange(of: focusTrigger) { _, focused in
                retire()
                if focused != nil { schedule() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                schedule()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
                      frame.height > 0, frame.minY < UIScreen.main.bounds.height else { retire(); return }
                schedule()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                retire()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retire()
            }
    }

    private func retire() {
        gate.invalidate()
        delayed?.cancel()
        delayed = nil
    }

    private func schedule() {
        retire() // coalesce keyboard show/frame and focus changes
        guard isActive, stillCurrent(), let ticket = gate.issue() else { return }
        delayed = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard !Task.isCancelled, gate.owns(ticket), stillCurrent() else { return }
            withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(id, anchor: anchor) }
            delayed = nil
        }
    }
}

struct TajikLettersBar: View {
    static let letters = ["ғ", "ӣ", "қ", "ӯ", "ҳ", "ҷ"]
    let onTap: (String) -> Void

    var body: some View {
        SpecialCharKeyboardBar(targetLanguage: .tajik, onInsert: onTap)
    }
}

struct SpecialCharKeyboardBar: View {
    let targetLanguage: Language
    let onInsert: (String) -> Void

    private var tokens: [String] {
        switch targetLanguage {
        case .tajik: return ["ғ", "ӣ", "қ", "ӯ", "ҳ", "ҷ"]
        case .uzbek: return ["oʻ", "gʻ", "ʼ", "sh", "ch"]
        case .russian: return ["ё", "ъ", "ь"]
        case .english: return []
        }
    }

    var body: some View {
        if !tokens.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tokens, id: \.self) { token in
                        Button {
                            onInsert(token)
                        } label: {
                            Text(token)
                                .font(.body.weight(.medium))
                                .foregroundStyle(AppTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .frame(minWidth: 44, minHeight: 44)
                                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(AppTheme.border.opacity(0.7), lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
            }
        }
    }
}

struct ParentGateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSuccess: () -> Void
    @State private var a = Int.random(in: 3...9)
    @State private var b = Int.random(in: 4...9)
    @State private var answer = ""
    @State private var wrong = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text(AppLanguage.localized("Parent Check"))
                    .font(.title3.bold())
                Text("To continue, solve: \(a) + \(b) = ?")
                    .font(.body)
                    .foregroundStyle(AppTheme.textSecondary)
                TextField("?", text: $answer)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                    .multilineTextAlignment(.center)
                if wrong {
                    Text("Try again")
                        .font(.caption)
                        .foregroundStyle(AppTheme.error)
                }
                Button(AppLanguage.localized("Continue")) {
                    if Int(answer.trimmingCharacters(in: .whitespaces)) == a + b {
                        dismiss()
                        onSuccess()
                    } else {
                        wrong = true
                    }
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
            .padding(24)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct WordRowView: View {
    let language: Language
    let headword: String
    let pos: PartOfSpeech?
    let preview: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            LanguageTag(language: language)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 8) {
                    Text(headword)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    if let pos {
                        PosBadge(label: pos.label)
                    }
                }
                if !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if currentX + size.width > maxWidth, currentX > 0 {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if currentX + size.width > bounds.maxX, currentX > bounds.minX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct AudioSessionRouteState: Equatable {
    private(set) var appliedCategory: AVAudioSession.Category?
    private(set) var appliedMode: AVAudioSession.Mode?
    private(set) var appliedOptions: AVAudioSession.CategoryOptions?
    private(set) var isActive: Bool = false

    func needsCategoryUpdate(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) -> Bool {
        appliedCategory != category || appliedMode != mode || appliedOptions != options
    }

    mutating func markApplied(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions,
        active: Bool
    ) {
        appliedCategory = category
        appliedMode = mode
        appliedOptions = options
        isActive = active
    }

    mutating func markInactive() {
        isActive = false
    }
}

final class AudioSessionCoordinator: @unchecked Sendable {
    static let shared = AudioSessionCoordinator()

    private let queue = DispatchQueue(label: "tj.tajikdictionary.audio-session", qos: .userInitiated)
    private var routeState = AudioSessionRouteState()

    private init() {}

    func activate(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions = [],
        onMainReady: @escaping @MainActor (Error?) -> Void
    ) {
        queue.async { [self] in
            var activationError: Error?
            let session = AVAudioSession.sharedInstance()
            let needsCategory = routeState.needsCategoryUpdate(category: category, mode: mode, options: options)
            if needsCategory {
                do {
                    try session.setCategory(category, mode: mode, options: options)
                } catch {
                    activationError = error
                }
            }
            if activationError == nil && (needsCategory || !routeState.isActive) {
                do {
                    try session.setActive(true)
                    routeState.markApplied(category: category, mode: mode, options: options, active: true)
                } catch {
                    activationError = error
                }
            }
            if let err = activationError as NSError? {
                audioLogger.error("AudioSession activate failed: \(err.domain, privacy: .public) code=\(err.code)")
            }
            // Dispatch via GCD instead of `Task { @MainActor in }` so AVSpeechSynthesizer
            // is never invoked inside a Swift Concurrency task context.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    onMainReady(activationError)
                }
            }
        }
    }

    /// Serialize native player hardware work with audio-session route changes.
    func performPlaybackWork(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    func deactivate(options: AVAudioSession.SetActiveOptions = .notifyOthersOnDeactivation) {
        queue.async { [self] in
            try? AVAudioSession.sharedInstance().setActive(false, options: options)
            routeState.markInactive()
        }
    }
}

// AVSpeechSynthesizer.speak queues an utterance; it does not acknowledge
// actual audible playback. A submission receipt is deliberately not progress.
enum SpeechSubmissionOutcome: Equatable, Sendable {
    case submitted
    case unavailable
    case revoked
}

enum DeferredSpeechAdmission {
    static func denial(tokenMatches: Bool, ownerCurrent: Bool,
                       activationSucceeded: Bool, voiceAvailable: Bool) -> SpeechSubmissionOutcome? {
        guard tokenMatches, ownerCurrent else { return .revoked }
        guard activationSucceeded, voiceAvailable else { return .unavailable }
        return nil
    }
}

@MainActor
final class SpeechSpeaker {
    static let shared = SpeechSpeaker()

    private let synthesizer = AVSpeechSynthesizer()
    private var speakToken = 0

    private init() {}

    func canSpeak(_ language: Language) -> Bool {
        switch language {
        case .russian, .english:
            return true
        case .tajik:
            return AVSpeechSynthesisVoice(language: "tg-TJ") != nil
        case .uzbek:
            return AVSpeechSynthesisVoice(language: "uz-UZ") != nil || AVSpeechSynthesisVoice(language: "tr-TR") != nil
        }
    }

    func speakSlow(_ text: String, language: Language) {
        speak(text, language: language, rate: 0.35)
    }

    func speak(_ text: String, language: Language, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let playbackRate: Float = rate < 0.42 ? 0.75 : 1.0
        if SentenceAudioPlayer.shared.hasAudio(for: language, text: trimmed) {
            speakToken += 1
            if synthesizer.isSpeaking {
                synthesizer.stopSpeaking(at: .immediate)
            }
            if SentenceAudioPlayer.shared.playSentence(language: language, text: trimmed, rate: playbackRate) {
                return
            }
        }
        let localeId: String
        switch language {
        case .tajik:
            guard AVSpeechSynthesisVoice(language: "tg-TJ") != nil else { return }
            localeId = "tg-TJ"
        case .russian:
            localeId = "ru-RU"
        case .english:
            localeId = "en-US"
        case .uzbek:
            if AVSpeechSynthesisVoice(language: "uz-UZ") != nil {
                localeId = "uz-UZ"
            } else if AVSpeechSynthesisVoice(language: "tr-TR") != nil {
                localeId = "tr-TR"
            } else {
                return
            }
        }
        speak(text, localeIdentifier: localeId, rate: rate)
    }

    func speak(_ text: String, localeIdentifier: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        speak(text, localeIdentifier: localeIdentifier, rate: rate, admit: nil, onSubmission: nil)
    }

    func speak(_ text: String, localeIdentifier: String, rate: Float,
               admit: (@MainActor () -> Bool)?,
               onSubmission: (@MainActor (SpeechSubmissionOutcome) -> Void)?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An invalid stale request cannot stop a newer caller's audio.
        guard admit?() != false else { onSubmission?(.revoked); return }
        guard !trimmed.isEmpty else { onSubmission?(.unavailable); return }
        SentenceAudioPlayer.shared.stop()
        speakToken += 1
        let token = speakToken
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        AudioSessionCoordinator.shared.activate(
            category: .playback,
            mode: .spokenAudio,
            options: [.mixWithOthers, .duckOthers]
        ) { [weak self] error in
            guard let self, self.speakToken == token else { onSubmission?(.revoked); return }
            let ownerCurrent = admit?() ?? true
            // Recheck after the injected read-only admission as well. An
            // activation failure is never a successful speech submission.
            if let denial = DeferredSpeechAdmission.denial(
                tokenMatches: self.speakToken == token, ownerCurrent: ownerCurrent,
                activationSucceeded: error == nil, voiceAvailable: true
            ) {
                onSubmission?(denial)
                return
            }
            let voice = AVSpeechSynthesisVoice(language: localeIdentifier)
            // Preserve the legacy default caller's voice fallback. An explicitly
            // owner-bound request must have a real requested-language voice.
            let stillCurrent = admit?() ?? true
            if let denial = DeferredSpeechAdmission.denial(
                tokenMatches: self.speakToken == token, ownerCurrent: stillCurrent,
                activationSucceeded: true, voiceAvailable: admit == nil || voice != nil
            ) {
                onSubmission?(denial)
                return
            }
            if self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = voice
            utterance.rate = rate
            guard self.speakToken == token, admit?() != false,
                  self.speakToken == token else {
                onSubmission?(.revoked)
                return
            }
            self.synthesizer.speak(utterance)
            guard self.speakToken == token, admit?() != false, self.speakToken == token else {
                // A re-entrant callback cannot publish a stale submission or
                // stop a replacement generation.
                if self.speakToken == token { self.synthesizer.stopSpeaking(at: .immediate) }
                onSubmission?(.revoked)
                return
            }
            onSubmission?(.submitted)
        }
    }

    func stop() {
        speakToken += 1
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        SentenceAudioPlayer.shared.stop()
    }
}

enum TopicLocalization {
    static func displayName(for topic: String) -> String {
        switch topic.lowercased() {
        case "adjectives": return AppLanguage.localized( "Adjectives")
        case "verbs": return AppLanguage.localized( "Verbs")
        case "nature": return AppLanguage.localized( "Nature")
        case "education": return AppLanguage.localized( "Education")
        case "time": return AppLanguage.localized( "Time")
        case "animals": return AppLanguage.localized( "Animals")
        case "food": return AppLanguage.localized( "Food")
        case "body": return AppLanguage.localized( "Body")
        case "family": return AppLanguage.localized( "Family")
        case "home": return AppLanguage.localized( "Home")
        case "travel": return AppLanguage.localized( "Travel")
        case "grammar": return AppLanguage.localized( "Grammar")
        case "colors": return AppLanguage.localized( "Colors")
        case "numbers": return AppLanguage.localized( "Numbers")
        case "pronouns": return AppLanguage.localized( "Pronouns")
        case "greetings": return AppLanguage.localized( "Greetings")
        case "language": return AppLanguage.localized( "Language")
        case "basics": return AppLanguage.localized( "Basics")
        case "abstract": return AppLanguage.localized( "Abstract")
        case "questions": return AppLanguage.localized( "Questions")
        case "places": return AppLanguage.localized( "Places")
        case "people": return AppLanguage.localized( "People")
        case "health": return AppLanguage.localized( "Health")
        case "work": return AppLanguage.localized( "Work")
        case "feelings": return AppLanguage.localized( "Feelings")
        default: return topic.capitalized
        }
    }
}

enum StudyDurationFormatter {
    static func format(seconds: Int) -> String {
        if seconds < 60 {
            return AppLanguage.localized( "\(max(0, seconds)) s")
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return AppLanguage.localized( "\(minutes) min")
        }
        let hours = minutes / 60
        let remMin = minutes % 60
        return AppLanguage.localized( "\(hours) h \(remMin) m")
    }
}

/// UIKit text field wrapper that disables predictive word suggestions, autocorrection,
/// spell checking, smart quotes/dashes, inline predictions, and the QuickType bar.
struct NoSuggestionsTextField: UIViewRepresentable {
    var placeholder: String
    @Binding var text: String
    var asciiOnly: Bool = false
    var isEnabled: Bool = true
    var returnKeyType: UIReturnKeyType = .send
    var focus: Binding<Bool>? = nil
    var borderStyle: UITextField.BorderStyle = .roundedRect
    var font: UIFont? = nil
    var textAlignment: NSTextAlignment = .natural
    var capitalization: UITextAutocapitalizationType = .none
    var accessibilityName: String? = nil
    var dismissOnReturn: Bool = false
    var allowEmptyReturn: Bool = false
    var onEditingBegan: (() -> Void)? = nil
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private final class WindowAwareField: UITextField {
        var onWindowAvailable: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onWindowAvailable?() }
        }
    }

    func makeUIView(context: Context) -> UITextField {
        let field = WindowAwareField()
        let coordinator = context.coordinator
        field.onWindowAvailable = { [weak field, weak coordinator] in
            guard let field, let coordinator else { return }
            coordinator.synchronizeFocus(field)
        }
        field.borderStyle = borderStyle
        field.font = font ?? .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.autocapitalizationType = capitalization
        field.textAlignment = textAlignment
        field.returnKeyType = returnKeyType
        field.enablesReturnKeyAutomatically = !allowEmptyReturn
        if #available(iOS 17.0, *) {
            field.inlinePredictionType = .no
        }
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        field.delegate = context.coordinator
        configure(field)
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.updating = true
        configure(uiView)
        // Never replace an active marked string from a multilingual IME.
        if uiView.markedTextRange == nil, !(uiView.text ?? "").utf8.elementsEqual(text.utf8) {
            uiView.text = text
        }
        coordinator.updating = false
        coordinator.synchronizeFocus(uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let fallbackHeight = ceil((uiView.font?.lineHeight ?? 22) + (borderStyle == .roundedRect ? 14 : 0))
        let fittedWidth: CGFloat
        let fittedHeight: CGFloat
        if AssessmentEditorMeasurementBudget.permitsFullMeasurement(uiView.text ?? "") {
            let raw = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            fittedWidth = raw.width.isFinite && raw.width > 0 ? ceil(raw.width) : 160
            fittedHeight = raw.height.isFinite && raw.height > 0 ? ceil(raw.height) : fallbackHeight
        } else {
            fittedWidth = 160
            fittedHeight = fallbackHeight
        }
        let width: CGFloat
        if let proposedWidth = proposal.width {
            width = proposedWidth.isFinite ? max(0, proposedWidth) : proposedWidth
        } else {
            width = fittedWidth
        }
        return CGSize(width: width, height: fittedHeight)
    }

    private func configure(_ field: UITextField) {
        field.borderStyle = borderStyle
        field.font = font ?? .preferredFont(forTextStyle: .body)
        field.textAlignment = textAlignment
        field.autocapitalizationType = capitalization
        field.enablesReturnKeyAutomatically = !allowEmptyReturn
        field.accessibilityLabel = accessibilityName ?? placeholder
        if field.returnKeyType != returnKeyType {
            field.returnKeyType = returnKeyType
            if field.isFirstResponder { field.reloadInputViews() }
        }
        if field.placeholder != placeholder {
            field.placeholder = placeholder
        }
        if field.isEnabled != isEnabled {
            if !isEnabled && field.isFirstResponder {
                field.resignFirstResponder()
            }
            field.isEnabled = isEnabled
        }
        let targetType: UIKeyboardType = asciiOnly ? .asciiCapable : .default
        if field.keyboardType != targetType {
            field.keyboardType = targetType
            if field.isFirstResponder {
                field.reloadInputViews()
            }
        }
    }

    static func dismantleUIView(_ uiView: UITextField, coordinator: Coordinator) {
        coordinator.mounted = false
        (uiView as? WindowAwareField)?.onWindowAvailable = nil
        if uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
        uiView.removeTarget(coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        uiView.delegate = nil
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NoSuggestionsTextField
        var mounted = true
        var updating = false

        init(_ parent: NoSuggestionsTextField) {
            self.parent = parent
        }

        func synchronizeFocus(_ field: UITextField) {
            guard let wanted = parent.focus?.wrappedValue,
                  wanted != field.isFirstResponder else { return }
            // Responder changes can call back into SwiftUI; perform them after
            // the current view update and re-read the current mounted binding.
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.mounted,
                      let wanted = self.parent.focus?.wrappedValue else { return }
                if wanted, self.parent.isEnabled, field.window != nil, !field.isFirstResponder {
                    field.becomeFirstResponder()
                } else if (!wanted || !self.parent.isEnabled), field.isFirstResponder {
                    field.resignFirstResponder()
                }
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            guard mounted, !updating, parent.isEnabled else { return }
            if parent.focus?.wrappedValue == false { parent.focus?.wrappedValue = true }
            parent.onEditingBegan?()
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            guard mounted, !updating else { return }
            commitUnmarkedText(textField)
            if parent.focus?.wrappedValue == true { parent.focus?.wrappedValue = false }
        }

        private func commitUnmarkedText(_ sender: UITextField) {
            guard mounted, !updating, parent.isEnabled,
                  sender.markedTextRange == nil else { return }
            let value = sender.text ?? ""
            if !parent.text.utf8.elementsEqual(value.utf8) { parent.text = value }
        }

        @objc func textDidChange(_ sender: UITextField) { commitUnmarkedText(sender) }

        func textFieldDidChangeSelection(_ textField: UITextField) {
            // Certain IMEs commit a marked string by changing only selection.
            commitUnmarkedText(textField)
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard mounted, !updating, parent.isEnabled,
                  textField.markedTextRange == nil else { return false }
            let committed = textField.text ?? ""
            guard parent.allowEmptyReturn || !committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            commitUnmarkedText(textField)
            parent.onSubmit()
            if parent.dismissOnReturn { textField.resignFirstResponder() }
            return false
        }
    }
}


/// The assessment keeps oversized raw drafts editable. Avoid asking TextKit
/// to measure their entire document with an unbounded proposed height.
enum AssessmentEditorMeasurementBudget {
    static func permitsFullMeasurement(_ raw: String) -> Bool {
        raw.utf8.prefix(4_001).count <= 4_000
    }
}

/// Multiline grammar-assessment entry. Keep regular writing tools' keyboards
/// untouched. UITextView retains ordinary language input and multiline Return.
struct NoSuggestionsAssessmentEditor: UIViewRepresentable {
    @Binding var text: String
    var isEnabled: Bool = true
    var capitalization: UITextAutocapitalizationType = .sentences
    var accessibilityName: String
    var minLines: Int = 4
    var maxLines: Int = 8

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocapitalizationType = capitalization
        view.inlinePredictionType = .no
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        view.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        view.isEditable = isEnabled
        view.accessibilityLabel = accessibilityName
        view.autocapitalizationType = capitalization
        if !isEnabled && view.isFirstResponder { view.resignFirstResponder() }
        if view.markedTextRange == nil, !(view.text ?? "").utf8.elementsEqual(text.utf8) { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let line = uiView.font?.lineHeight ?? 22
        let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let maximumHeight = CGFloat(maxLines) * line + inset
        // Use the native field's actual text, including active IME composition,
        // not only the last committed SwiftUI binding. Preserve all raw text.
        guard AssessmentEditorMeasurementBudget.permitsFullMeasurement(uiView.text ?? "") else {
            return CGSize(width: width, height: maximumHeight)
        }
        let wanted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(wanted, CGFloat(minLines) * line + inset), maximumHeight))
    }

    static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        coordinator.mounted = false
        if view.isFirstResponder { view.resignFirstResponder() }
        view.delegate = nil
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NoSuggestionsAssessmentEditor
        var mounted = true
        var updating = false
        init(_ parent: NoSuggestionsAssessmentEditor) { self.parent = parent }
        private func commitUnmarkedText(_ textView: UITextView) {
            guard mounted, !updating, parent.isEnabled, textView.markedTextRange == nil else { return }
            let value = textView.text ?? ""
            if !parent.text.utf8.elementsEqual(value.utf8) { parent.text = value }
        }
        func textViewDidChange(_ textView: UITextView) { commitUnmarkedText(textView) }
        func textViewDidChangeSelection(_ textView: UITextView) { commitUnmarkedText(textView) }
        func textViewDidEndEditing(_ textView: UITextView) { commitUnmarkedText(textView) }
    }
}
