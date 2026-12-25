import Foundation
import SwiftUI
import SwiftData
import UIKit
import HarperBridge

enum SentenceCheck {
    // Same existing sentence boundaries, but retain the exact terminators
    // rather than rewriting questions/exclamations into statements.
    static func sentences(in input: String) -> [String] {
        let pattern = #"(?i)(?<!\bMr)(?<!\bMs)(?<!\bDr)(?<!\bMrs)(?<!\bProf)\.(?!\d)|[!?\n\r…。！？]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = input as NSString
        var endings: [Int] = []
        for match in regex.matches(in: input, range: NSRange(location: 0, length: text.length)) {
            let end = NSMaxRange(match.range)
            // Adjacent punctuation matches belong to the same terminator.
            // This retains ellipses, punctuation runs and trailing newlines.
            if endings.last == match.range.location { endings[endings.count - 1] = end }
            else { endings.append(end) }
        }
        if endings.last != text.length { endings.append(text.length) }
        var start = 0
        return endings.compactMap { end in
            let value = text.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            start = end
            return value.range(of: "[a-zA-Z]", options: .regularExpression) != nil ? value : nil
        }
    }

    static func issues(in sentence: String) -> [WritingGrammarIssue] {
        WritingAnalyzer.analyze(text: sentence, dueWords: [], targetWords: []).issues
    }
}

/// Captures the exact mounted writing owner (including profile incarnation,
/// context, mode and entitlement activation), visit and byte-exact draft.
struct SentenceCheckRequest: Equatable {
    let owner: WritingStudioOwner
    let visit: UUID
    let revision: UUID
    let draft: [UInt8]
}

enum SentenceCheckAdmission {
    static func permits(request: SentenceCheckRequest, current: SentenceCheckRequest?,
                        completed: SentenceCheckRequest?, isCancelled: Bool,
                        count: Int, remaining: Int?) -> Bool {
        !isCancelled && current == request && completed != request && count > 0 &&
            (remaining.map { count <= $0 } ?? true)
    }

    /// This is synchronous: stale or incomplete results cannot spend the
    /// allowance, and the actual SettingsStore consumes only the current quota.
    static func accept(request: SentenceCheckRequest, current: SentenceCheckRequest?,
                       completed: SentenceCheckRequest?, isCancelled: Bool,
                       count: Int, resultsCount: Int, remaining: Int?,
                       consume: () -> Bool) -> Bool {
        guard resultsCount == count,
              permits(request: request, current: current, completed: completed,
                      isCancelled: isCancelled, count: count, remaining: remaining) else { return false }
        return consume()
    }
}

private struct CheckedSentenceResult: Identifiable {
    let id: Int
    let sentence: String
    let issues: [WritingGrammarIssue]
}

struct SentenceCheckView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var checked: [CheckedSentenceResult] = []
    @State private var analysisSlot = WritingStudioAnalysisSlot()
    private var isChecking: Bool { analysisSlot.isBusy }
    @State private var checkTask: Task<Void, Never>?
    @State private var message: String?
    @State private var owner: WritingStudioOwner?
    @State private var didCaptureOwner = false
    @State private var visible = false
    @State private var visit: UUID?
    @State private var revision = UUID()
    @State private var completedRequest: SentenceCheckRequest?
    var word: String? = nil

    private var currentOwner: WritingStudioOwner? {
        WritingStudioOwner.verified(mountedOrigin, context: modelContext, settings: settings)
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var currentRequest: SentenceCheckRequest? {
        guard visible, foreground, let owner, owner == currentOwner, let visit else { return nil }
        return SentenceCheckRequest(owner: owner, visit: visit, revision: revision, draft: Array(draft.utf8))
    }

    var body: some View {
        Group {
            if currentRequest != nil { editor }
            else {
                VStack(spacing: 8) {
                    Text(AppLanguage.localized("Saved data unavailable"))
                        .font(.headline)
                    Text(AppLanguage.localized("Close this screen and try again."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            visible = true
            if !didCaptureOwner {
                didCaptureOwner = true
                owner = currentOwner
            }
            resumeIfCurrent()
        }
        .onChange(of: currentOwner) { _, observed in
            if owner != observed { retireOwner() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resumeIfCurrent() } else { suspendVisit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            suspendVisit()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            resumeIfCurrent()
        }
        .onDisappear {
            visible = false
            suspendVisit()
        }
    }

    private var editor: some View {
        let rendered = currentRequest
        return VStack(alignment: .leading, spacing: 12) {
            Label(AppLanguage.localized("English grammar check"), systemImage: "text.badge.checkmark")
                .font(.headline)
            Text(AppLanguage.localized("Checks common English mistakes on this device. It can miss errors."))
                .font(.caption).foregroundStyle(.secondary)
            if let word { Text(AppLanguage.localized("Try using “\(word)” in a sentence.")).font(.subheadline) }
            TextField(AppLanguage.localized("Yesterday I go to school."), text: Binding(
                get: { draft },
                set: { value in
                    // The same live text field may deliver multiple keystrokes
                    // before SwiftUI re-renders. Fence the owner/visit, then
                    // rotate the draft receipt on each admitted edit.
                    guard let rendered, let current = currentRequest,
                          current.owner == rendered.owner, current.visit == rendered.visit,
                          !draft.utf8.elementsEqual(value.utf8) else { return }
                    // Rotate synchronously for every edit, even A -> B -> A.
                    revision = UUID()
                    cancelCheck()
                    draft = value
                    message = nil
                    checked = []
                    completedRequest = nil
                }
            ), axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let left = settings.remaining(.sentences, now: context.date)
                VStack(alignment: .leading, spacing: 8) {
                    if settings.allowanceStorageUnavailable(.sentences, now: context.date) {
                        Text(AppLanguage.localized("Today's check allowance is unavailable. Your draft remains editable."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        if let left {
                            Text(AppLanguage.localized("\(left) of 3 free sentences left today")).font(.caption)
                        }
                        if left == 0 {
                            StudyUpgrade("Check more sentences with Plus, or come back tomorrow.", hiddenMessage: AppLanguage.localized("Daily sentence check limit reached. Try again tomorrow."))
                        } else {
                            Button { check(rendered) } label: {
                                HStack(spacing: 8) {
                                    if isChecking {
                                        ProgressView().controlSize(.small).accessibilityHidden(true)
                                    }
                                    Text(isChecking
                                         ? AppLanguage.localized("Analyzing tokens & grammar offline…")
                                         : AppLanguage.localized("Check grammar"))
                                }
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(isChecking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !checked.isEmpty)
                        }
                    }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            ForEach(checked) { result in
                Divider()
                Text(result.sentence).font(.subheadline.bold())
                if result.issues.isEmpty {
                    Text(AppLanguage.localized("No common mistakes found.")).foregroundStyle(.secondary)
                }
                ForEach(result.issues) { issue in
                    Text("“\(issue.snippet)”").foregroundStyle(.orange)
                    if !issue.suggestion.isEmpty { Text(issue.localizedSuggestion) }
                    Text(issue.explanation).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func cancelCheck() {
        // Logical retirement must not free the physical grammar-thread slot.
        // The matching continuation releases it when native work actually ends.
        checkTask?.cancel()
    }

    private func suspendVisit() {
        visit = nil
        quietRetireResults()
    }

    private func quietRetireResults() {
        cancelCheck()
        // An already charged/confirmed result remains associated with this draft
        // for this exact owner; it must not be recharged on an ordinary pause.
        // Unconfirmed work never survives a visit boundary.
        message = nil
    }

    private func retireOwner() {
        suspendVisit()
        owner = nil
        revision = UUID()
        draft = ""
        checked = []
        completedRequest = nil
    }

    private func resumeIfCurrent() {
        guard visible, foreground, let owner, owner == currentOwner else { return }
        if visit == nil {
            visit = UUID()
        }
    }

    private func quotaMessage(_ count: Int) -> String {
        AppLanguage.localized("This passage has \(count) sentences. Shorten it to fit today’s allowance. No checks were used.")
    }

    private func check(_ rendered: SentenceCheckRequest?) {
        guard let request = rendered, request == currentRequest, checked.isEmpty, !isChecking else { return }
        let allowanceDate = Date.now
        if settings.allowanceStorageUnavailable(.sentences, now: allowanceDate) {
            message = AppLanguage.localized("Today's check allowance is unavailable. Your draft remains editable.")
            return
        }
        guard request.draft.count <= 4000 else {
            message = AppLanguage.localized("Please check a shorter passage.")
            return
        }
        let sentences = SentenceCheck.sentences(in: String(decoding: request.draft, as: UTF8.self))
        guard !sentences.isEmpty else {
            message = AppLanguage.localized("Enter an English sentence to check.")
            return
        }
        guard SentenceCheckAdmission.permits(request: request, current: currentRequest,
            completed: completedRequest, isCancelled: false, count: sentences.count,
            remaining: settings.remaining(.sentences, now: allowanceDate)) else {
            message = quotaMessage(sentences.count)
            return
        }
        guard let checkID = analysisSlot.begin() else { return }
        message = nil
        checkTask = Task { @MainActor in
            guard !Task.isCancelled else {
                finishCheck(checkID)
                return
            }
            let results = await HarperGrammarChecker.runOnGrammarThread {
                sentences.enumerated().map { index, sentence in
                    CheckedSentenceResult(id: index, sentence: sentence, issues: SentenceCheck.issues(in: sentence))
                }
            }
            // An obsolete completion cannot clear a later check's spinner.
            guard finishCheck(checkID) else { return }
            let allowanceDate = Date.now
            guard request == currentRequest, !Task.isCancelled,
                  completedRequest != request, results.map(\.sentence) == sentences else { return }
            // No suspension between current ownership/draft proof, actual
            // allowance consumption and publication. Concurrent local checks
            // may have used the allowance while this analysis was running.
            guard SentenceCheckAdmission.accept(request: request, current: currentRequest,
                completed: completedRequest, isCancelled: Task.isCancelled, count: sentences.count,
                resultsCount: results.count, remaining: settings.remaining(.sentences, now: allowanceDate),
                consume: { settings.consume(.sentences, count: sentences.count, now: allowanceDate) }) else {
                message = settings.allowanceStorageUnavailable(.sentences, now: allowanceDate)
                    ? AppLanguage.localized("Today's check allowance is unavailable. Your draft remains editable.")
                    : quotaMessage(sentences.count)
                return
            }
            checked = results
            completedRequest = request
        }
    }

    @discardableResult
    private func finishCheck(_ id: UUID) -> Bool {
        guard analysisSlot.finish(id) else { return false }
        checkTask = nil
        return true
    }
}
