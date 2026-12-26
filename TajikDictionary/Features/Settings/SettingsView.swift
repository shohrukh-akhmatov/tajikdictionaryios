import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct SettingsExternalLinkScope: Equatable {
    let owner: WordGameMountedOwner
    let visit: UUID
    let localeRevision: UUID
}

private struct SettingsPurchasePresentation: Identifiable, Equatable {
    let scope: SettingsExternalLinkScope
    let offerRevision: UUID
    let request: StudyUpgradePaywallRequest
    var id: UUID { request.id }
}

struct SettingsExternalLinkRequest: Identifiable, Equatable {
    let id: UUID
    let scope: SettingsExternalLinkScope
    let target: SettingsExternalDestination
    let language: AppLanguage
    let url: URL

    func isCurrent(_ current: SettingsExternalLinkScope?, language: AppLanguage) -> Bool {
        current == scope && self.language == language &&
            url.absoluteString == target.url(language: language).absoluteString
    }
}

/// The existing parental challenge authorizes exactly one captured link, never
/// a general permission or a later action for another learner.
struct SettingsExternalLinkGate {
    private(set) var pending: SettingsExternalLinkRequest?
    // Remains occupied until this presentation actually dismisses, even after
    // success or invalidation. A successor cannot begin during old dismissal.
    private(set) var presentedID: UUID?

    static func adultURL(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                         language: AppLanguage) -> URL? {
        guard request.scope.owner.kind == .adult, request.isCurrent(current, language: language) else { return nil }
        return request.url
    }

    static func permitsAdsPrivacy(_ rendered: SettingsExternalLinkScope?, current: SettingsExternalLinkScope?,
                                   sdkChild: Bool) -> Bool {
        guard let rendered, rendered == current, rendered.owner.kind == .adult else { return false }
        return !sdkChild
    }

    static func permitsPrivacyAction(_ action: UUID, activeAction: UUID?,
                                     rendered: SettingsExternalLinkScope, current: SettingsExternalLinkScope?,
                                     presentationReady: Bool, mountedAuthority: Bool, sdkChild: Bool) -> Bool {
        activeAction == action && presentationReady && mountedAuthority &&
            permitsAdsPrivacy(rendered, current: current, sdkChild: sdkChild)
    }

    mutating func beginChild(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                             language: AppLanguage) -> Bool {
        guard pending == nil, presentedID == nil, request.scope.owner.kind == .child,
              request.isCurrent(current, language: language) else { return false }
        pending = request
        presentedID = request.id
        return true
    }

    mutating func consumeChild(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                               language: AppLanguage) -> URL? {
        guard pending == request else { return nil }
        pending = nil
        guard request.scope.owner.kind == .child, request.isCurrent(current, language: language) else { return nil }
        return request.url
    }

    mutating func retire() { pending = nil }

    mutating func finishDismissal(_ id: UUID) {
        guard presentedID == id else { return }
        if pending?.id == id { pending = nil }
        presentedID = nil
    }
}

enum SettingsBackupPickerKind: Equatable {
    case export, inspect
}

struct SettingsBackupPickerScope: Equatable {
    let mounted: SettingsExternalLinkScope
    let registry: [QualifiedStoreRegistryIdentity]
}

struct SettingsBackupPickerOperation: Equatable, Identifiable {
    let id: UUID
    let kind: SettingsBackupPickerKind
    let scope: SettingsBackupPickerScope
}

/// The system picker owns its presentation until that exact callback drains.
/// Retiring authority does not adopt a late result or free an unrelated picker.
struct SettingsBackupPickerGate {
    private(set) var active: SettingsBackupPickerOperation?
    private(set) var presented: SettingsBackupPickerOperation?
    // An admitted file provider can block even after cooperative cancellation.
    // Do not open a successor until this exact inspection worker actually ends.
    private(set) var processing: SettingsBackupPickerOperation?

    var isBusy: Bool { active != nil || presented != nil || processing != nil }

    mutating func begin(_ kind: SettingsBackupPickerKind, rendered: SettingsBackupPickerScope?,
                        current: SettingsBackupPickerScope?, foreground: Bool) -> SettingsBackupPickerOperation? {
        guard !isBusy, foreground, let rendered, rendered == current,
              rendered.mounted.owner.kind == .adult else { return nil }
        let operation = SettingsBackupPickerOperation(id: UUID(), kind: kind, scope: rendered)
        active = operation
        presented = operation
        return operation
    }

    func permits(_ operation: SettingsBackupPickerOperation, current: SettingsBackupPickerScope?) -> Bool {
        active == operation && current == operation.scope && operation.scope.mounted.owner.kind == .adult
    }

    // The export snapshot is captured synchronously on its owning actor. Its
    // pure byte validation may suspend; no file picker exists during this phase.
    mutating func beginExportPreparation(_ operation: SettingsBackupPickerOperation,
                                         current: SettingsBackupPickerScope?) -> Bool {
        guard presented == operation, operation.kind == .export, processing == nil,
              permits(operation, current: current) else { return false }
        presented = nil
        processing = operation
        return true
    }

    mutating func finishExportPreparation(_ operation: SettingsBackupPickerOperation,
                                          current: SettingsBackupPickerScope?,
                                          foreground: Bool, valid: Bool) -> Bool {
        guard presented == nil, processing == operation, operation.kind == .export else { return false }
        let admitted = permits(operation, current: current) && foreground && valid
        processing = nil
        if admitted {
            presented = operation
        } else if active == operation {
            active = nil
        }
        return admitted
    }

    mutating func drain(_ operation: SettingsBackupPickerOperation,
                        current: SettingsBackupPickerScope?) -> Bool {
        guard presented == operation else { return false }
        let admitted = permits(operation, current: current)
        presented = nil
        if admitted && operation.kind == .inspect { processing = operation }
        if active == operation && (!admitted || operation.kind == .export) { active = nil }
        return admitted
    }

    mutating func cancel(_ operation: SettingsBackupPickerOperation) {
        guard presented == operation else { return }
        presented = nil
        if active == operation { active = nil }
    }

    mutating func finishInspection(_ operation: SettingsBackupPickerOperation,
                                   current: SettingsBackupPickerScope?) -> Bool {
        guard presented == nil, operation.kind == .inspect, processing == operation else { return false }
        let admitted = permits(operation, current: current)
        processing = nil
        if active == operation { active = nil }
        return admitted
    }

    mutating func retire() { active = nil }
}

enum SettingsRoutineAnchorLabel {
    static func display(_ anchor: RoutineAnchor) -> String {
        switch anchor {
        case .morningTea: return AppLanguage.localized("After morning tea")
        case .commute: return AppLanguage.localized("On the commute")
        case .lunch: return AppLanguage.localized("Lunch break")
        case .evening: return AppLanguage.localized("Before sleep")
        }
    }
}

private struct SettingsBackupPickerMessage {
    let scope: SettingsBackupPickerScope
    let text: String
}

struct SettingsView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(SettingsStore.self) private var settings

    @Query private var dailyLogs: [DailyStudyLog]
    @State private var info: DictionaryInfo?
    @Environment(\.scenePhase) private var backupScenePhase
    @State private var exportDocument: FavoritesBackupDocument?
    @State private var backupGate = SettingsBackupPickerGate()
    @State private var backupPresented = false
    @State private var backupTask: Task<Void, Never>?
    @State private var backupMessage: SettingsBackupPickerMessage?
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var placementLaunch: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var classicLaunch: StudyClassicLaunchReceipt?
    @State private var classicMountedID: UUID?
    @State private var classicVisit: UUID?
    @State private var classicRevision = UUID()
    @State private var showProfileSwitcher = false
    @State private var purchasePresentation: SettingsPurchasePresentation?
    @State private var purchaseOfferRevision = UUID()
    private var showPlusSheet: Bool { purchasePresentation != nil }
    @State private var supportPayload: SupportEmailPayload?
    @State private var externalMountedOwner: WordGameMountedOwner?
    @State private var externalOwnerCaptured = false
    @State private var externalVisit: UUID?
    @State private var externalLocaleRevision = UUID()
    @State private var externalLinkGate = SettingsExternalLinkGate()
    @State private var parentLinkRequest: SettingsExternalLinkRequest?
    @State private var privacyActionID: UUID?
    @State private var privacyTask: Task<Void, Never>?
    @State private var privacyMessage: String?

    private var currentExternalOwner: WordGameMountedOwner? {
        guard let origin = wordGameOrigin,
              let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin),
              owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              owner.profileID.utf8.elementsEqual(origin.profileID.utf8) else { return nil }
        return owner
    }

    private var externalScope: SettingsExternalLinkScope? {
        guard let owner = externalMountedOwner, owner == currentExternalOwner,
              settings.appLanguage == AppLanguage.current, let visit = externalVisit else { return nil }
        return .init(owner: owner, visit: visit, localeRevision: externalLocaleRevision)
    }

    private var reminderForeground: Bool {
        AmbientReminderForeground.isCurrent(sceneActive: backupScenePhase == .active)
    }

    private var reminderScope: AmbientReminderPermissionScope? {
        guard let mounted = externalScope,
              settings.admitsMountedProfileAuthority(mounted.owner) else { return nil }
        return .init(owner: mounted.owner, visit: mounted.visit,
                     localeRevision: mounted.localeRevision, preferenceRevision: settings.reminderPreferenceRevision)
    }

    private func retireReminderForThisVisit(showRetry: Bool = false) {
        guard let request = settings.reminderPermissionGate.authorizedRequest,
              request.scope.owner == externalMountedOwner, request.scope.visit == externalVisit else { return }
        settings.retireReminderPermission(showRetry: showRetry)
    }

    private func changeReminder(_ enabled: Bool, rendered: AmbientReminderPermissionScope?) {
        guard let rendered, rendered == reminderScope, reminderForeground else { return }
        if !enabled {
            // OFF can retire an unresolved request. Its completion still owns
            // the outstanding latch, but it cannot enable a newer state.
            settings.disableReminderExplicitly()
            AmbientNotificationManager.shared.revokeLessonImmediately()
            return
        }
        guard let request = settings.beginReminderPermission(rendered: rendered,
                                                             current: reminderScope,
                                                             foreground: reminderForeground) else { return }
        retirePrivacyAction()
        Task { @MainActor in
            let granted = await AmbientNotificationManager.shared.requestLessonAuthorizationFromExplicitAction(
                stillCurrent: {
                    !Task.isCancelled && settings.permitsReminderPermission(
                        request, current: reminderScope, foreground: reminderForeground)
                }
            )
            // Always drain the exact request, even when it has lost authority.
            settings.finishReminderPermission(request, current: reminderScope,
                                              foreground: reminderForeground,
                                              granted: granted && !Task.isCancelled)
        }
    }

    private var backupScope: SettingsBackupPickerScope? {
        guard backupScenePhase != .background, UIApplication.shared.applicationState != .background,
              let mounted = externalScope, mounted.owner.kind == .adult,
              let rows = settings.backupRegistryRowsIfAdmitted(mounted.owner) else { return nil }
        return .init(mounted: mounted, registry: rows)
    }

    private var backupForeground: Bool {
        backupScenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private func retireBackupPicker() {
        backupGate.retire()
        // Keep the exact processing latch and task until the worker really
        // drains. Cancellation cannot recall a blocking provider read.
        backupTask?.cancel()
        backupMessage = nil
        exportDocument = nil
        // Do not release the presentation latch yet: a stale system callback
        // must drain its own ID before another picker may begin in this view.
        backupPresented = false
    }

    private func setBackupMessage(_ text: String, operation: SettingsBackupPickerOperation) {
        guard backupScope == operation.scope else { return }
        backupMessage = .init(scope: operation.scope, text: text)
    }

    private var backupMayPresent: Bool {
        backupForeground && !showProfileSwitcher && !showPlusSheet && parentLinkRequest == nil &&
            externalLinkGate.presentedID == nil && supportPayload == nil && placementLaunch == nil &&
            privacyMessage == nil && settings.reminderPermissionGate.outstanding == nil
    }

    private func beginBackup(_ kind: SettingsBackupPickerKind, rendered: SettingsBackupPickerScope?) {
        guard let operation = backupGate.begin(kind, rendered: rendered, current: backupScope,
                                               foreground: backupForeground) else { return }
        retirePrivacyAction()
        backupMessage = nil
        if kind == .export {
            // Exact adult scope is already reserved before constructing private
            // export bytes. Export remains an explicit local system file choice.
            guard backupGate.permits(operation, current: backupScope), backupForeground,
                  let data = try? settings.exportAllProfilesData(),
                  backupGate.permits(operation, current: backupScope), backupForeground else {
                backupGate.cancel(operation)
                setBackupMessage(AppLanguage.localized("Could not save backup file"), operation: operation)
                return
            }
            guard backupGate.beginExportPreparation(operation, current: backupScope) else {
                backupGate.cancel(operation)
                return
            }
            backupTask = Task { @MainActor in
                let worker = Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { return false }
                    return FavoritesBackupImportPreflight.isValidatedProfileExport(data)
                }
                let valid = await withTaskCancellationHandler(operation: { await worker.value },
                                                               onCancel: { worker.cancel() })
                guard backupGate.processing == operation else { return }
                let canPresent = !Task.isCancelled && backupMayPresent
                let mayReportFailure = canPresent && backupGate.permits(operation, current: backupScope)
                let admitted = backupGate.finishExportPreparation(operation, current: backupScope,
                                                                  foreground: canPresent, valid: valid)
                backupTask = nil
                if admitted {
                    exportDocument = FavoritesBackupDocument(data: data)
                    backupPresented = true
                } else if mayReportFailure {
                    setBackupMessage(AppLanguage.localized("Could not save backup file"), operation: operation)
                }
            }
            return
        }
        backupPresented = true
    }

    private func backupPresentationBinding(_ operation: SettingsBackupPickerOperation) -> Binding<Bool> {
        Binding(get: {
            backupGate.presented == operation && backupPresented && backupGate.permits(operation, current: backupScope)
        }, set: { value in
            guard backupGate.presented == operation,
                  !value || backupGate.permits(operation, current: backupScope) else { return }
            backupPresented = value
        })
    }

    private func cancelBackupPresentation(_ operation: SettingsBackupPickerOperation) {
        guard backupGate.presented == operation else { return }
        backupGate.cancel(operation)
        backupPresented = false
        exportDocument = nil
    }

    private func completeBackupExport(_ operation: SettingsBackupPickerOperation,
                                      result: Result<URL, Error>) {
        guard backupGate.presented == operation else { return }
        let admitted = backupGate.drain(operation, current: backupScope)
        backupPresented = false
        exportDocument = nil
        guard admitted else { return }
        switch result {
        case .success:
            setBackupMessage(AppLanguage.localized("JSON file exported"), operation: operation)
        case .failure:
            setBackupMessage(AppLanguage.localized("Could not save backup file"), operation: operation)
        }
        // Already-admitted system export is not reversible here.
    }

    private func completeBackupImport(_ operation: SettingsBackupPickerOperation,
                                      result: Result<[URL], Error>) {
        guard backupGate.presented == operation else { return }
        let admitted = backupGate.drain(operation, current: backupScope)
        backupPresented = false
        guard admitted else { return }
        guard case .success(let urls) = result, urls.count == 1, let url = urls.first else {
            if backupGate.finishInspection(operation, current: backupScope) {
                setBackupMessage(AppLanguage.localized("Could not read backup file"), operation: operation)
            }
            return
        }
        backupTask = Task { @MainActor in
            guard !Task.isCancelled, backupGate.permits(operation, current: backupScope) else {
                if backupGate.processing == operation {
                    _ = backupGate.finishInspection(operation, current: backupScope)
                    backupTask = nil
                }
                return
            }
            // Only a user-selected URL from this exact admitted picker may enter
            // the bounded read-only preflight. No stored data or restore writer.
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return false }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    guard !Task.isCancelled else { return false }
                    let input = try FileHandle(forReadingFrom: url)
                    defer { try? input.close() }
                    var data = Data()
                    let limit = FavoritesBackupImportPreflight.maxBytes
                    while data.count <= limit {
                        guard !Task.isCancelled else { return false }
                        guard let part = try input.read(upToCount: min(65536, limit + 1 - data.count)),
                              !part.isEmpty else { break }
                        data.append(part)
                    }
                    guard !Task.isCancelled else { return false }
                    if case .refused = FavoritesBackupImportPreflight.inspect(data) { return false }
                    return true
                } catch { return false }
            }
            let valid = await withTaskCancellationHandler(operation: { await worker.value },
                                                          onCancel: { worker.cancel() })
            guard backupGate.processing == operation else { return }
            // worker.value has actually returned, so only this exact old
            // operation may release the processing latch. Revoked authority
            // still cannot publish, even if its provider returned valid bytes.
            let admitted = backupGate.finishInspection(operation, current: backupScope)
            backupTask = nil
            guard !Task.isCancelled, admitted else { return }
            setBackupMessage(valid
                ? AppLanguage.localized("Keep the original file. Restore is unavailable until saved words can be matched safely. No data was changed.")
                : AppLanguage.localized("Could not read backup file"), operation: operation)
        }
    }

    @ViewBuilder
    private func backupPicker(_ operation: SettingsBackupPickerOperation) -> some View {
        // A dedicated identity captures the original operation in every callback,
        // including the SDK's separate cancellation path (iOS 17+).
        if operation.kind == .export {
            Color.clear.frame(width: 0, height: 0)
                .fileExporter(isPresented: backupPresentationBinding(operation),
                              document: backupGate.permits(operation, current: backupScope) ? exportDocument : nil,
                              contentTypes: [.json], defaultFilename: "zabonomuz-profiles",
                              onCompletion: { completeBackupExport(operation, result: $0) },
                              onCancellation: { cancelBackupPresentation(operation) })
        } else {
            Color.clear.frame(width: 0, height: 0)
                .fileImporter(isPresented: backupPresentationBinding(operation),
                              allowedContentTypes: [.json], allowsMultipleSelection: false,
                              onCompletion: { completeBackupImport(operation, result: $0) },
                              onCancellation: { cancelBackupPresentation(operation) })
        }
    }

    private func invalidateExternalLocale() {
        retireReminderForThisVisit()
        externalLocaleRevision = UUID()
        retireExternalPendingActions()
    }

    private var externalLanguageBinding: Binding<AppLanguage> {
        Binding(get: { settings.appLanguage }, set: { proposed in
            guard proposed != settings.appLanguage else { return }
            // The mounted Settings picker invalidates synchronously, including
            // A -> B -> A before a coalesced SwiftUI observation.
            invalidateExternalLocale()
            settings.appLanguage = proposed
        })
    }

    private func retireExternalActions() {
        retireReminderForThisVisit()
        externalVisit = nil
        retireExternalPendingActions()
    }

    private func retireExternalPendingActions() {
        externalLinkGate.retire()
        retirePurchasePresentation()
        parentLinkRequest = nil
        retirePrivacyAction()
        retireBackupPicker()
    }

    private func externalLinkButton(_ target: SettingsExternalDestination, title: String, symbol: String,
                                    scope: SettingsExternalLinkScope?) -> some View {
        let renderedLanguage = AppLanguage.current
        let url = target.url(language: renderedLanguage)
        return Button {
            guard let scope, scope == externalScope else { return }
            let request = SettingsExternalLinkRequest(id: UUID(), scope: scope, target: target,
                                                      language: renderedLanguage, url: url)
            let language = AppLanguage.current
            if let approved = SettingsExternalLinkGate.adultURL(request, current: externalScope, language: language) {
                retirePrivacyAction()
                openURL(approved)
            } else if externalLinkGate.beginChild(request, current: externalScope, language: language) {
                retirePrivacyAction()
                parentLinkRequest = request
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(scope == nil)
    }

    private var privacyPresentationReady: Bool {
        reminderForeground && privacyMessage == nil && !showProfileSwitcher && !showPlusSheet &&
            parentLinkRequest == nil && externalLinkGate.presentedID == nil &&
            supportPayload == nil && placementLaunch == nil && !backupPresented &&
            !backupGate.isBusy && settings.reminderPermissionGate.outstanding == nil
    }

    private func retirePrivacyAction() {
        privacyTask?.cancel()
        privacyTask = nil
        privacyActionID = nil
        privacyMessage = nil
    }

    private func privacyActionIsCurrent(_ action: UUID, rendered: SettingsExternalLinkScope) -> Bool {
        SettingsExternalLinkGate.permitsPrivacyAction(action, activeAction: privacyActionID,
            rendered: rendered, current: externalScope, presentationReady: privacyPresentationReady,
            mountedAuthority: settings.admitsMountedProfileAuthority(rendered.owner),
            sdkChild: AdsManager.shared.isChildProfileActive)
    }

    private func presentAdsPrivacy(_ rendered: SettingsExternalLinkScope?) {
        guard let rendered, privacyActionID == nil, privacyPresentationReady,
              SettingsExternalLinkGate.permitsAdsPrivacy(rendered, current: externalScope,
                  sdkChild: AdsManager.shared.isChildProfileActive) else { return }
        let action = UUID()
        privacyActionID = action
        privacyTask = Task { @MainActor in
            guard privacyActionID == action else { return }
            defer {
                if privacyActionID == action {
                    privacyActionID = nil
                    privacyTask = nil
                }
            }
            guard !Task.isCancelled, privacyActionIsCurrent(action, rendered: rendered) else { return }
            let outcome = await AdsManager.shared.presentPrivacyOptions(stillCurrentVisit: {
                !Task.isCancelled && privacyActionIsCurrent(action, rendered: rendered)
            })
            guard !Task.isCancelled, privacyActionIsCurrent(action, rendered: rendered) else { return }
            switch outcome {
            case .presented: break
            case .notRequired:
                privacyMessage = AppLanguage.localized("Ad privacy options are not required right now.")
            case .unavailable:
                privacyMessage = AppLanguage.localized("Ad consent unavailable")
            }
        }
    }

    private var classicOrigin: WordGameLaunchOrigin? {
        guard let captured = StudyClassicMountAdmission.capture(settings: settings, context: modelContext,
                                                                origin: wordGameOrigin),
              captured.owner == externalMountedOwner else { return nil }
        return captured
    }

    private var classicOtherPresentation: Bool {
        placementLaunch != nil || showProfileSwitcher || showPlusSheet || supportPayload != nil ||
            parentLinkRequest != nil || privacyActionID != nil || privacyMessage != nil || backupGate.isBusy
    }

    private var renderedClassicReceipt: StudyClassicLaunchReceipt? {
        guard classicLaunch == nil, backupForeground, !classicOtherPresentation,
              let visit = classicVisit, let origin = classicOrigin, let repository else { return nil }
        return .init(origin: origin, repositoryID: ObjectIdentifier(repository), parentVisit: visit,
                     sourceRevision: classicRevision, source: .smartMix)
    }

    private func openClassicStudy(_ receipt: StudyClassicLaunchReceipt?) {
        guard classicLaunch == nil, let receipt,
              receipt.admitsTap(parentVisit: classicVisit, sourceRevision: classicRevision,
                                source: .smartMix, origin: classicOrigin,
                                repositoryID: repository.map { ObjectIdentifier($0) },
                                foreground: backupForeground, optionsVisible: classicVisit != nil,
                                otherPresentation: classicOtherPresentation) else { return }
        classicMountedID = nil
        classicLaunch = receipt
    }

    private func admitClassicStudyMount(_ receipt: StudyClassicLaunchReceipt) -> Bool {
        // Normal navigation retires the parent visit. Only the exact pending handoff
        // can be consumed, and the original learner/session/mode/repository must still match.
        guard receipt.admitsInitialMount(pending: classicLaunch, mountedID: classicMountedID,
                                        sourceRevision: classicRevision, source: .smartMix,
                                        origin: classicOrigin, repositoryID: repository.map { ObjectIdentifier($0) },
                                        foreground: backupForeground, optionsVisible: true,
                                        otherPresentation: classicOtherPresentation) else { return false }
        classicMountedID = receipt.id
        return true
    }

    private func retirePendingClassicStudy() {
        classicRevision = UUID()
        if classicMountedID == nil { classicLaunch = nil }
    }

    private func learningSection(_ renderedReminderScope: AmbientReminderPermissionScope?,
                                 placement renderedPlacement: SettingsStore.PracticeCheckLaunchReceipt?,
                                 classic renderedClassic: StudyClassicLaunchReceipt?) -> some View {
        Section(AppLanguage.localized( "Learning")) {
            learningProfileAndGoals()
            learningReminderRows(renderedReminderScope)
            learningNavigationRows(renderedPlacement, classic: renderedClassic)
        }
    }

    @ViewBuilder
    private func learningProfileAndGoals() -> some View {
        @Bindable var settings = settings
        Button {
            retirePrivacyAction()
            showProfileSwitcher = true
        } label: {
            HStack(spacing: 12) {
                ProfileAvatarCircle(
                    avatar: settings.activeProfile.avatar,
                    colorHex: settings.activeProfile.colorHex,
                    size: 34,
                    fontSize: 17
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.activeProfile.localizedDisplayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(AppLanguage.localized( "\(min(settings.profiles.count, settings.studyPlan.profileLimit)) / \(settings.studyPlan.profileLimit) profiles"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if settings.studyPlan == .pro && settings.profiles.count >= 2 {
            Toggle(AppLanguage.localized( "Ask “Who's learning?” on Learn tab"), isOn: $settings.askWhoIsLearning)
        }

        Picker(AppLanguage.localized( "Daily word goal"), selection: $settings.dailyGoal) {
            ForEach(SettingsStore.dailyGoalOptions(current: settings.dailyGoal), id: \.self) { goal in
                Text("\(goal)").tag(goal)
            }
        }
        .pickerStyle(.menu)

        Picker(AppLanguage.localized("Weekly goal (days/week)"), selection: $settings.weeklyGoalDays) {
            ForEach([2, 3, 5, 7], id: \.self) { days in
                Text("\(days)").tag(days)
            }
        }
        .pickerStyle(.segmented)

        Toggle(AppLanguage.localized("Auto-learn every lookup"), isOn: $settings.autoLearnAllLookups)
    }

    @ViewBuilder
    private func learningReminderRows(_ renderedReminderScope: AmbientReminderPermissionScope?) -> some View {
        @Bindable var settings = settings
        Toggle(AppLanguage.localized("Practice reminders"), isOn: Binding(
            get: { settings.notificationsEnabled },
            set: { changeReminder($0, rendered: renderedReminderScope) }
        ))
        .disabled(renderedReminderScope == nil || !reminderForeground ||
                  (!settings.notificationsEnabled && settings.reminderPermissionGate.outstanding != nil))
        if let request = settings.reminderPermissionGate.authorizedRequest,
           request.scope == renderedReminderScope {
            HStack {
                ProgressView()
                Spacer()
                Button(AppLanguage.localized("Cancel")) {
                    changeReminder(false, rendered: renderedReminderScope)
                }
                .disabled(!reminderForeground)
            }
        }
        if settings.reminderPermissionUnconfirmed, renderedReminderScope != nil {
            Text(AppLanguage.localized("Reminder permission could not be confirmed. Check notification settings and try again."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if settings.notificationsEnabled {
            Picker(AppLanguage.localized("When works best for practice?"), selection: $settings.routineAnchor) {
                ForEach(RoutineAnchor.allCases, id: \.self) { anchor in
                    Text(SettingsRoutineAnchorLabel.display(anchor)).tag(anchor)
                }
            }
            Toggle(AppLanguage.localized("Hide meaning on lock screen"), isOn: $settings.lockScreenPrivate)
        }
    }

    @ViewBuilder
    private func learningNavigationRows(_ renderedPlacement: SettingsStore.PracticeCheckLaunchReceipt?,
                                        classic renderedClassic: StudyClassicLaunchReceipt?) -> some View {
        Button {
            guard placementLaunch == nil, let renderedPlacement,
                  settings.isCurrentPracticeCheckLaunch(renderedPlacement, owningContext: modelContext,
                                                        mountedOrigin: wordGameOrigin) else { return }
            retirePrivacyAction()
            placementLaunch = renderedPlacement
        } label: {
            LabeledContent(
                AppLanguage.localized( "Level Test"),
                value: settings.placementLevel.map { "\($0.rawValue) · \($0.title)" } ?? AppLanguage.localized( "Not taken")
            )
        }
        .disabled(renderedPlacement == nil)

        Button {
            openClassicStudy(renderedClassic)
        } label: {
            HStack {
                Label(AppLanguage.localized( "Flashcards"), systemImage: "graduationcap")
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .disabled(renderedClassic == nil)
        NavigationLink {
            GrammarGuideView()
        } label: {
            Label(AppLanguage.localized( "Tajik Alphabet & Grammar"), systemImage: "text.book.closed")
        }
        .disabled(privacyActionID != nil)
    }

    private var purchaseOtherPresentation: Bool {
        placementLaunch != nil || classicLaunch != nil || showProfileSwitcher || supportPayload != nil ||
            parentLinkRequest != nil || privacyActionID != nil || privacyMessage != nil || backupGate.isBusy
    }

    private func retirePurchasePresentation() {
        purchasePresentation = nil
        purchaseOfferRevision = UUID()
    }

    @ViewBuilder
    private func purchaseManagementSection(_ renderedScope: SettingsExternalLinkScope?) -> some View {
        let renderedOfferRevision = purchaseOfferRevision
        if let renderedScope, renderedScope.owner.kind == .adult {
            Section {
                Button {
                    guard renderedScope == externalScope, renderedOfferRevision == purchaseOfferRevision,
                          backupForeground, purchasePresentation == nil, !purchaseOtherPresentation else { return }
                    retirePrivacyAction()
                    let receipt = PaywallAdultReceipt(id: UUID(), owner: renderedScope.owner)
                    purchasePresentation = .init(scope: renderedScope, offerRevision: renderedOfferRevision,
                        request: .init(receipt: receipt, visit: renderedScope.visit))
                } label: {
                    Label(AppLanguage.localized(StudyPlanOfferPolicy.offersEnabled ? "Jahon plans" : "Restore purchases"),
                          systemImage: StudyPlanOfferPolicy.offersEnabled ? "sparkles" : "arrow.clockwise")
                }
                .disabled(!backupForeground || classicOtherPresentation)
            }
        }
    }

    private func backupSection(_ renderedBackupScope: SettingsBackupPickerScope?) -> some View {
        Section(AppLanguage.localized( "Backup & Transfer")) {
            HStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.up")
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLanguage.localized( "Local backup"))
                        .font(.subheadline.weight(.semibold))
                    Text(AppLanguage.localized("Choose where to save a JSON file. Automatic cloud backup is unavailable."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                beginBackup(.export, rendered: renderedBackupScope)
            } label: {
                Label(AppLanguage.localized( "Export profiles as JSON"), systemImage: "square.and.arrow.up")
            }
            .disabled(backupGate.isBusy)

            Button {
                beginBackup(.inspect, rendered: renderedBackupScope)
            } label: {
                Label(AppLanguage.localized( "Check backup file"), systemImage: "square.and.arrow.down")
            }
            .disabled(backupGate.isBusy)

            if renderedBackupScope == nil {
                Text(AppLanguage.localized("Saved data unavailable"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let backupMessage, backupMessage.scope == backupScope {
                Text(backupMessage.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        .disabled(renderedBackupScope == nil || !backupForeground)
    }

    private func aboutSection(_ renderedExternalScope: SettingsExternalLinkScope?) -> some View {
        Section(AppLanguage.localized( "About")) {
            LabeledContent(AppLanguage.localized( "App"), value: "\(BrandConfig.appDisplayName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
            LabeledContent(AppLanguage.localized( "Dictionary version"), value: info?.dataVersion ?? "…")
            if let formatted = DictionaryStatsFormatter.formatLines(from: info?.stats) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLanguage.localized( "Offline word counts"))
                    Text(formatted.languagesLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let extrasLine = formatted.extrasLine {
                        Text(extrasLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            #if DEBUG
            LabeledContent(AppLanguage.localized("Advertisement"),
                           value: AdsManager.shared.localizedDiagnosticStatus())
            #endif
            Button {
                retirePrivacyAction()
                let diagnostics = SupportDiagnostics.buildSummary(extraContext: [
                    ("App language", settings.appLanguage.rawValue),
                    ("Dictionary mode", settings.mode.title),
                    ("Production ads enabled", AdConfig.isEnabled ? "true" : "false"),
                    ("Banner dispatch allowed by build", AdConfig.canLoadBanners ? "true" : "false"),
                    ("Ads startup status", AdsManager.shared.diagnosticCode),
                ])
                supportPayload = SupportEmailPayload(
                    subject: "\(BrandConfig.appDisplayName) Feedback",
                    initialNote: "",
                    diagnostics: diagnostics
                )
            } label: {
                Label(AppLanguage.localized("Report a mistake / Suggest a word"), systemImage: "envelope")
            }
            externalLinkButton(.website, title: AppLanguage.localized( "Website"),
                               symbol: "globe", scope: renderedExternalScope)
            externalLinkButton(.support, title: AppLanguage.localized( "Support"),
                               symbol: "questionmark.circle", scope: renderedExternalScope)
            externalLinkButton(.privacyPolicy, title: AppLanguage.localized( "Privacy Policy"),
                               symbol: "hand.raised.square", scope: renderedExternalScope)
            externalLinkButton(.termsOfUse, title: AppLanguage.localized( "Terms of Use"),
                               symbol: "doc.text", scope: renderedExternalScope)
            Text(AppLanguage.localized("Frequency data: Leipzig Corpora Collection (CC BY 4.0) & OpenSubtitles 2018"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            if SettingsExternalLinkGate.permitsAdsPrivacy(renderedExternalScope, current: externalScope,
                sdkChild: AdsManager.shared.isChildProfileActive) {
                Button {
                    presentAdsPrivacy(renderedExternalScope)
                } label: {
                    Label(AppLanguage.localized( "Privacy settings"), systemImage: "hand.raised")
                }
                .disabled(privacyActionID != nil)
                if privacyActionID != nil {
                    HStack {
                        ProgressView()
                        Spacer()
                        Button(AppLanguage.localized("Cancel")) { retirePrivacyAction() }
                    }
                }
            }
        }
    }

    @State private var showDeleteOnlineAccountConfirm = false
    @State private var isDeletingOnlineAccount = false
    @State private var onlineAccountMessage: String?
    @State private var deletionConfirmProfileID: String?
    @State private var deletionConfirmActivation: UUID?
    @State private var deletionConfirmScope: AccountDeletionScope?
    @State private var deletionRoutePermit = AccountDeletionPermit(active: false)
    @State private var deletionRouteVisible = false
    @State private var deletionRouteWitness: AccountDeletionPermit.Witness?

    private func retireDeletionVisit() {
        deletionRoutePermit.retire(active: false)
        deletionRouteWitness = nil
        deletionConfirmScope = nil
        deletionConfirmProfileID = nil
        deletionConfirmActivation = nil
        showDeleteOnlineAccountConfirm = false
        onlineAccountMessage = nil
    }

    var body: some View {
        @Bindable var settings = settings
        let renderedExternalScope = externalScope
        let renderedDeletionProfile = settings.activeProfile.id
        let renderedDeletionActivation = settings.savedWordActivation
        let renderedDeletionOwner = settings.deletionOwnerWitness()
        let renderedDeletionVisit = deletionRouteWitness
        let renderedBackupScope = backupScope
        let renderedReminderScope = reminderScope
        let renderedPlacement = settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext, mountedOrigin: wordGameOrigin)
        let renderedClassic = renderedClassicReceipt
        NavigationStack {
            Form {
                Section("Immersion Mode") {
                    Picker("L1 Support Level", selection: $settings.immersionMode) {
                        ForEach(ImmersionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }

                Section("Offline Audio & Study Packs") {
                    let enWordClips = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: false).count
                    let enSentenceClips = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true).count
                    HStack {
                        VStack(alignment: .leading) {
                            Text("English Offline Audio Pack").font(.body.weight(.medium))
                            Text("\(enWordClips) bundled audio clips (\(enSentenceClips) sentence clips)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: enWordClips > 0 ? "checkmark.circle.fill" : "speaker.wave.2.circle")
                            .foregroundStyle(enWordClips > 0 ? .green : .secondary)
                    }
                    HStack {
                        VStack(alignment: .leading) {
                            Text("A0–C2 Grammar & CEFR Packs").font(.body.weight(.medium))
                            Text("233 grammar topics & offline sentence drills").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }

                purchaseManagementSection(renderedExternalScope)

                Section(AppLanguage.localized("App language")) {
                    Picker(AppLanguage.localized("App language"), selection: externalLanguageBinding) {
                        ForEach(AppLanguage.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(AppLanguage.localized( "Appearance")) {
                    Picker(AppLanguage.localized( "Theme"), selection: $settings.theme) {
                        ForEach(ThemeSetting.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker(AppLanguage.localized( "Word size"), selection: $settings.fontScale) {
                        ForEach(FontScaleSetting.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(AppLanguage.localized( "Pronunciation")) {
                    Toggle(AppLanguage.localized( "Slow speech (0.75×)"), isOn: $settings.slowSpeech)
                }

                learningSection(renderedReminderScope, placement: renderedPlacement, classic: renderedClassic)

                backupSection(renderedBackupScope)

                if !settings.activeProfile.isChild {
                    Section(AppLanguage.localized("Online Account")) {
                        let hasAccount = FirebaseOnlineIdentityManager.shared.hasStoredOnlineAccount(profileId: settings.activeProfile.id)
                        let deletionPending = FirebaseOnlineIdentityManager.shared.hasPendingDeletion(profileId: settings.activeProfile.id)
                        HStack {
                            Text(AppLanguage.localized("Online Duels"))
                            Spacer()
                            Text(deletionPending ? AppLanguage.localized("Online account deletion is pending.") :
                                (hasAccount ? AppLanguage.localized("Connected") : AppLanguage.localized("Not connected")))
                                .foregroundStyle(.secondary)
                        }
                        if hasAccount {
                            Button(role: .destructive) {
                                guard let owner = renderedDeletionOwner, let visit = renderedDeletionVisit,
                                      settings.ownsDeletionOwner(owner), visit.isCurrent,
                                      settings.activeProfile.id.utf8.elementsEqual(renderedDeletionProfile.utf8),
                                      settings.savedWordActivation == renderedDeletionActivation else { return }
                                deletionConfirmScope = AccountDeletionScope(owner: owner, visit: visit)
                                deletionConfirmProfileID = renderedDeletionProfile
                                deletionConfirmActivation = renderedDeletionActivation
                                showDeleteOnlineAccountConfirm = true
                            } label: {
                                if isDeletingOnlineAccount {
                                    ProgressView()
                                } else {
                                    Label(AppLanguage.localized("Delete Online Account"), systemImage: "trash")
                                }
                            }
                            .disabled(isDeletingOnlineAccount)
                        }
                        if let onlineAccountMessage {
                            Text(onlineAccountMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                aboutSection(renderedExternalScope)
            }
            .alert(AppLanguage.localized("Delete Online Account?"), isPresented: $showDeleteOnlineAccountConfirm) {
                Button(AppLanguage.localized("Cancel"), role: .cancel) {
                    deletionConfirmScope = nil
                    deletionConfirmProfileID = nil
                    deletionConfirmActivation = nil
                }
                Button(AppLanguage.localized("Delete"), role: .destructive) {
                    guard let scope = deletionConfirmScope, scope.isCurrent,
                          let profileID = deletionConfirmProfileID, let activation = deletionConfirmActivation,
                          settings.activeProfile.id.utf8.elementsEqual(profileID.utf8),
                          activation == settings.savedWordActivation else { return }
                    deletionConfirmScope = nil
                    deletionConfirmProfileID = nil
                    deletionConfirmActivation = nil
                    isDeletingOnlineAccount = true
                    Task { @MainActor in
                        defer { isDeletingOnlineAccount = false }
                        // The original confirmed profile/activation values are
                        // captured before this Task can start on a later turn.
                        guard scope.isCurrent, settings.activeProfile.id.utf8.elementsEqual(profileID.utf8),
                              settings.savedWordActivation == activation else { return }
                        let outcome = await FirebaseOnlineIdentityManager.shared.deleteOnlineAccount(settings: settings, scope: scope)
                        guard scope.isCurrent, settings.activeProfile.id.utf8.elementsEqual(profileID.utf8),
                              settings.savedWordActivation == activation else { return }
                        switch outcome {
                        case .requested: onlineAccountMessage = AppLanguage.localized("Online account deletion requested. Your account is not yet deleted.")
                        case .unconfirmed: onlineAccountMessage = AppLanguage.localized("Deletion request could not be confirmed. Retry the same request.")
                        case .unavailable: onlineAccountMessage = AppLanguage.localized("Could not delete online account.")
                        }
                    }
                }
            } message: {
                Text(AppLanguage.localized("This requests deletion of your online account. Local dictionary data stays on this device."))
            }
            .navigationTitle(AppLanguage.localized( "Settings"))
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .task {
                info = try? await repository?.info()
            }
            .onAppear {
                deletionRouteVisible = true
                deletionRoutePermit.retire(active: UIApplication.shared.applicationState == .active)
                deletionRouteWitness = deletionRoutePermit.capture()
                if !externalOwnerCaptured {
                    externalOwnerCaptured = true
                    externalMountedOwner = currentExternalOwner
                }
                if externalVisit == nil, externalMountedOwner != nil,
                   externalMountedOwner == currentExternalOwner { externalVisit = UUID() }
                if classicVisit == nil {
                    // A new parent appearance must not resurrect a pending
                    // destination whose original visit left before child mount.
                    if classicLaunch != nil && classicMountedID == nil { retirePendingClassicStudy() }
                    classicVisit = UUID()
                }
            }
            .onChange(of: currentExternalOwner) { _, _ in
                if externalMountedOwner != currentExternalOwner { retireExternalActions() }
            }
            .onChange(of: settings.appLanguage) { _, _ in
                invalidateExternalLocale()
                retirePendingClassicStudy()
            }
            .onChange(of: classicOrigin) { _, _ in retirePendingClassicStudy() }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in retirePendingClassicStudy() }
            .onChange(of: classicOtherPresentation) { _, presented in
                if presented { retirePendingClassicStudy() }
            }
            .onChange(of: classicLaunch?.id) { _, id in
                if id == nil {
                    classicMountedID = nil
                    classicRevision = UUID()
                }
            }
            .navigationDestination(item: $classicLaunch) { receipt in
                StudyView(launchReceipt: receipt, admitInitialMount: { admitClassicStudyMount(receipt) })
                    .id(receipt.id)
            }
            .onChange(of: backupScope) { _, current in
                if let active = backupGate.active, active.scope != current { retireBackupPicker() }
                else if backupMessage?.scope != current { backupMessage = nil }
            }
            .onChange(of: backupScenePhase) { _, phase in
                if phase != .active {
                    retirePendingClassicStudy()
                    retirePurchasePresentation()
                    retireReminderForThisVisit(showRetry: true)
                    retirePrivacyAction()
                }
                if phase == .background ||
                    (phase != .active && backupGate.processing?.kind == .export) { retireBackupPicker() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                // The process notification covers an inactive -> active cycle
                // that a coalesced scene observation might otherwise miss.
                retireDeletionVisit()
                retirePendingClassicStudy()
                retirePurchasePresentation()
                retireReminderForThisVisit(showRetry: true)
                retirePrivacyAction()
                // No picker has been opened for export preparation; an
                // away-and-back must retire the original validation authority.
                if backupGate.processing?.kind == .export { retireBackupPicker() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if deletionRouteVisible {
                    deletionRoutePermit.retire()
                    deletionRouteWitness = deletionRoutePermit.capture()
                }
            }
            .onDisappear {
                deletionRouteVisible = false
                retireDeletionVisit()
                classicVisit = nil
                if classicLaunch == nil { classicRevision = UUID() }
                retireExternalActions()
            }
            .alert(AppLanguage.localized("Privacy settings"), isPresented: Binding(
                get: { privacyMessage != nil }, set: { if !$0 { privacyMessage = nil } }
            )) {
                Button(AppLanguage.localized("OK"), role: .cancel) { privacyMessage = nil }
            } message: {
                Text(privacyMessage ?? "")
            }
            .sheet(item: $parentLinkRequest, onDismiss: {
                // beginChild refuses any successor until this dismissal returns.
                // The held presentation ID belongs only to the dismissed sheet.
                if let dismissedID = externalLinkGate.presentedID {
                    externalLinkGate.finishDismissal(dismissedID)
                }
            }) { request in
                ParentGateSheet {
                    // Consume before opening; cancellation or a stale/double
                    // callback can never remint a new request.
                    if let approved = externalLinkGate.consumeChild(request, current: externalScope,
                                                                    language: AppLanguage.current) {
                        retirePrivacyAction()
                        openURL(approved)
                    }
                    if parentLinkRequest?.id == request.id { parentLinkRequest = nil }
                }
                .id(request.id)
            }
            .fullScreenCover(item: $placementLaunch) { receipt in
                PracticeCheckLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .sheet(isPresented: $showProfileSwitcher) {
                ProfileSwitcherSheet()
            }
            .background {
                if let operation = backupGate.presented {
                    backupPicker(operation).id(operation.id)
                }
            }
            .sheet(item: $supportPayload) { payload in
                SupportFeedbackSheet(payload: payload)
            }
            .sheet(item: $purchasePresentation) { presented in
                PlusPaywallSheetView(upgradeAdmission: .init(request: presented.request, parentCurrent: {
                    purchasePresentation == presented && presented.offerRevision == purchaseOfferRevision &&
                        backupForeground && !purchaseOtherPresentation && presented.scope == externalScope
                }))
                .id(presented.id)
            }
        }
    }
}

struct FormattedDictionaryStats: Equatable {
    let languagesLine: String
    let extrasLine: String?
}

enum SettingsExternalDestination: CaseIterable, Equatable {
    case website, support, privacyPolicy, termsOfUse

    func url(language: AppLanguage) -> URL {
        let isRussian = language != .english
        switch self {
        case .website:
            return URL(string: "https://jahon.web.app/\(language.rawValue)/")!
        case .support:
            return URL(string: isRussian
                ? "https://shohrukh-akhmatov.github.io/support/?lang=ru"
                : "https://shohrukh-akhmatov.github.io/support/")!
        case .privacyPolicy:
            return URL(string: isRussian
                ? "https://jahon.web.app/ru/privacy.html"
                : "https://jahon.web.app/en/privacy.html")!
        case .termsOfUse:
            return URL(string: isRussian
                ? "https://jahon.web.app/ru/terms.html"
                : "https://jahon.web.app/en/terms.html")!
        }
    }
}

enum DictionaryStatsFormatter {
    private static func formatCount(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    static func formatLines(from rawStats: String?) -> FormattedDictionaryStats? {
        guard let rawStats,
              let data = rawStats.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        func intValue(_ key: String) -> Int? {
            if let num = dict[key] as? NSNumber { return num.intValue }
            if let str = dict[key] as? String { return Int(str) }
            return nil
        }

        var langParts: [String] = []
        if let tg = intValue("tg"), tg > 0 {
            langParts.append("\(Language.tajik.title): \(formatCount(tg))")
        }
        if let ru = intValue("ru"), ru > 0 {
            langParts.append("\(Language.russian.title): \(formatCount(ru))")
        }
        if let en = intValue("en"), en > 0 {
            langParts.append("\(Language.english.title): \(formatCount(en))")
        }
        guard !langParts.isEmpty else { return nil }

        var extraParts: [String] = []
        if let tr = intValue("translations"), tr > 0 {
            extraParts.append("\(AppLanguage.localized( "Translations")): \(formatCount(tr))")
        }
        if let cloze = intValue("cloze_cards"), cloze > 0 {
            extraParts.append("\(AppLanguage.localized( "Practice sentences")): \(formatCount(cloze))")
        } else if let examples = intValue("examples"), examples > 0 {
            extraParts.append("\(AppLanguage.localized( "Practice sentences")): \(formatCount(examples))")
        }

        return FormattedDictionaryStats(
            languagesLine: langParts.joined(separator: " · "),
            extrasLine: extraParts.isEmpty ? nil : extraParts.joined(separator: " · ")
        )
    }
}
