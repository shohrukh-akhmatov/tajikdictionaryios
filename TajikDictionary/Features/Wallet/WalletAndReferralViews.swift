import StoreKit
import SwiftData
import SwiftUI
import UIKit

struct PlusPaywallSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.isPresented) private var isPresented
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @State private var store = StoreKitManager.shared
    @State private var didMount = false
    @State private var presentationID: UUID?
    @State private var mountedReceipt: PaywallAdultReceipt?
    @State private var operationSceneID: ObjectIdentifier?
    @State private var operationEpoch = UUID()
    private let upgradeAdmission: StudyUpgradePaywallAdmission?

    // Existing unrelated callers retain the original mount admission. The
    // StudyUpgrade route supplies a frozen explicit receipt, never a fallback.
    init(upgradeAdmission: StudyUpgradePaywallAdmission? = nil) {
        self.upgradeAdmission = upgradeAdmission
    }

    @MainActor
    private var upgradeAdmissionCurrent: Bool {
        guard let upgradeAdmission else { return true }
        return upgradeAdmission.permits(observedOwner: observedOwner, mountID: presentationID,
            activeProfileID: settings.activeProfileId, mountedProfileID: mountedOrigin?.profileID,
            applicationActive: UIApplication.shared.applicationState == .active, sceneActive: scenePhase == .active)
    }

    @MainActor
    private var observedOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: mountedOrigin)
    }

    @MainActor
    private func currentReceipt() -> PaywallAdultReceipt? {
        guard isPresented, upgradeAdmissionCurrent, let mountedReceipt, presentationID == mountedReceipt.id,
              mountedReceipt.matches(observedOwner: observedOwner, activeReceipt: mountedReceipt),
              upgradeAdmission.map({ $0.request.receipt == mountedReceipt }) ?? true else { return nil }
        return mountedReceipt
    }

    @MainActor
    private var liveOperationSceneID: ObjectIdentifier? {
        // Match the root's fail-closed presenter policy: never adopt another
        // window's active scene when the original mounted scene is uncertain.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard scenes.count == 1, let scene = scenes.first, scene.activationState == .foregroundActive,
              scene.windows.filter(\.isKeyWindow).count == 1 else { return nil }
        return ObjectIdentifier(scene)
    }

    @MainActor
    private func operationCurrent(_ receipt: PaywallAdultReceipt, epoch: UUID) -> Bool {
        PaywallStoreOperationAdmission.permits(expected: receipt, current: currentReceipt(),
            expectedScene: operationSceneID, observedScene: liveOperationSceneID,
            renderedEpoch: epoch, liveEpoch: operationEpoch, sceneActive: scenePhase == .active,
            applicationActive: UIApplication.shared.applicationState == .active)
    }

    @MainActor
    private func retireReceipt() {
        if let mountedReceipt { store.retire(mountedReceipt) }
        mountedReceipt = nil
        operationSceneID = nil
        operationEpoch = UUID()
    }

    var body: some View {
        let renderedOwner = observedOwner
        let renderedPresentation = presentationID
        let receipt = currentReceipt()
        let renderedOperationEpoch = operationEpoch
        NavigationStack {
            if let receipt {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        paywallHero
                        catalogControl(receipt: receipt)

                        planCard(
                            title: AppLanguage.localized("Jahon Plus"),
                            subtitle: AppLanguage.localized("For a learner who wants more room to practice."),
                            icon: "sparkles",
                            emphasized: true
                        ) {
                            benefit("text.book.closed", AppLanguage.localized("Unlimited English sentence checks and reader translations."))
                            benefit("square.and.pencil", AppLanguage.localized("Unlimited offline Writing Studio checks."))
                            benefit("waveform.bubble", AppLanguage.localized("Written role-play and dictation practice."))
                            if AdConfig.isEnabled {
                                benefit("checkmark.shield", AppLanguage.localized("Study without ads."))
                            }
                            purchaseRows([.monthly, .yearly], receipt: receipt)
                        }

                        planCard(
                            title: AppLanguage.localized("Jahon Pro"),
                            subtitle: AppLanguage.localized("Everything in Plus, with separate space for each learner."),
                            icon: "person.2.fill"
                        ) {
                            benefit("person.2", AppLanguage.localized("Up to 3 learner profiles on this phone, each with separate progress."))
                            benefit("arrow.left.arrow.right", AppLanguage.localized("Switch between your local learner profiles."))
                            purchaseRows([.proMonthly, .proYearly], receipt: receipt)
                        }

                        planCard(
                            title: AppLanguage.localized("Free access"),
                            subtitle: AppLanguage.localized("Core learning stays free."),
                            icon: "book.closed"
                        ) {
                            benefit("books.vertical", AppLanguage.localized("Offline dictionary, basic lessons and vocabulary practice."))
                            benefit("graduationcap", AppLanguage.localized("Grammar topic, unit and level tests are free."))
                            benefit("text.bubble", AppLanguage.localized("3 English sentence checks and 20 reader translations each day."))
                            benefit("pencil.line", AppLanguage.localized("10 offline Writing Studio checks each day and unlimited local drafts."))
                        }

                        // Demo ads must not create a paid ad-removal offer.
                        if AdConfig.isEnabled {
                            planCard(
                                title: AppLanguage.localized("Remove Ads"),
                                subtitle: AppLanguage.localized("Ad-free study on one profile."),
                                icon: "checkmark.shield"
                            ) {
                                purchaseRows([.adFreeMonthly, .adFreeYearly], receipt: receipt)
                            }
                        }

                        AppCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(AppLanguage.localized("Already subscribed?"))
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Button {
                                    guard operationCurrent(receipt, epoch: renderedOperationEpoch) else { return }
                                    Task {
                                        await store.restore(settings: settings, receipt: receipt, context: modelContext,
                                                            mountedOrigin: mountedOrigin, currentReceipt: currentReceipt,
                                                            operationCurrent: { operationCurrent(receipt, epoch: renderedOperationEpoch) })
                                    }
                                } label: {
                                    Label(AppLanguage.localized("Restore purchases"), systemImage: "arrow.clockwise")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.adaptiveBordered)
                                .disabled(store.isPurchasing || store.catalogRequestInFlight || !operationCurrent(receipt, epoch: renderedOperationEpoch))
                            }
                            .padding(16)
                        }

                        AppCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(AppLanguage.localized("Subscription Terms"))
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(AppLanguage.localized("Payment is charged to your Apple ID account at confirmation of purchase. Subscriptions automatically renew unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in your App Store Account Settings."))
                                    .font(.footnote)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button(AppLanguage.localized("Privacy Policy")) {
                                    guard scenePhase == .active, UIApplication.shared.applicationState == .active,
                                          currentReceipt() == receipt else { return }
                                    openURL(SettingsExternalDestination.privacyPolicy.url(language: settings.appLanguage))
                                }
                                .buttonStyle(.adaptiveBorderless)
                                Button(AppLanguage.localized("Terms of Use")) {
                                    guard scenePhase == .active, UIApplication.shared.applicationState == .active,
                                          currentReceipt() == receipt else { return }
                                    openURL(SettingsExternalDestination.termsOfUse.url(language: settings.appLanguage))
                                }
                                .buttonStyle(.adaptiveBorderless)
                            }
                            .padding(16)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
                .background(AppTheme.background)
                .navigationTitle(AppLanguage.localized("Jahon plans"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppLanguage.localized("Done")) {
                            guard currentReceipt() == receipt else { return }
                            retireReceipt()
                            presentationID = nil
                            dismiss()
                        }
                    }
                }
            } else {
                VStack(spacing: 16) {
                    Text(AppLanguage.localized(renderedOwner?.kind == .child
                        ? "Ask a parent to manage subscriptions." : "Close this screen and try again."))
                        .multilineTextAlignment(.center)
                    Button(AppLanguage.localized("Close")) {
                        guard isPresented, let renderedPresentation, renderedPresentation == presentationID else { return }
                        retireReceipt()
                        presentationID = nil
                        dismiss()
                    }
                    .buttonStyle(.adaptiveBordered)
                }
                .padding()
                .navigationTitle(AppLanguage.localized("Jahon plans"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            // A retained child/stale sheet never upgrades its own authority on profile switch.
            if presentationID == nil { presentationID = upgradeAdmission?.request.receipt.id ?? UUID() }
            guard !didMount, let presentationID else { return }
            didMount = true
            if scenePhase == .active, UIApplication.shared.applicationState == .active {
                operationSceneID = liveOperationSceneID
            }
            if let upgradeAdmission {
                guard upgradeAdmissionCurrent else { return }
                mountedReceipt = upgradeAdmission.request.receipt
            } else {
                mountedReceipt = PaywallAdultReceipt.capture(settings: settings, context: modelContext,
                                                             mountedOrigin: mountedOrigin, mountID: presentationID)
            }
        }
        .onDisappear {
            retireReceipt()
            presentationID = nil
        }
        .onChange(of: renderedOwner) { _, _ in
            if let mountedReceipt, !mountedReceipt.matches(observedOwner: observedOwner, activeReceipt: mountedReceipt) {
                retireReceipt()
            }
        }
        .onChange(of: upgradeAdmissionCurrent) { _, allowed in
            if !allowed { retireReceipt() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { operationEpoch = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            operationEpoch = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
            if let scene = notification.object as? UIWindowScene,
               ObjectIdentifier(scene) == operationSceneID {
                operationEpoch = UUID()
            }
        }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                retireReceipt()
                presentationID = nil
            }
        }
    }

    private var paywallHero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppLanguage.localized("Jahon Plus"), systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            Text(AppLanguage.localized("Practice with confidence"))
                .font(.largeTitle.bold())
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(AppLanguage.localized("Choose the study tools that fit your day. Core learning stays free."))
                .font(.body)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [AppTheme.accentSoft, AppTheme.card], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(AppTheme.border, lineWidth: 1)
        )
    }

    private func catalogControl(receipt: PaywallAdultReceipt) -> some View {
        let epoch = operationEpoch
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(AppLanguage.localized("See your App Store prices"))
                    .font(.headline)
                    .foregroundStyle(AppTheme.textPrimary)
                Text(AppLanguage.localized("Choose a plan only after seeing its actual price and billing period."))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
                // Catalog requests remain explicit adult actions, never mount-triggered.
                Button {
                    guard operationCurrent(receipt, epoch: epoch) else { return }
                    Task {
                        await store.loadProducts(settings: settings, receipt: receipt, context: modelContext,
                                                 mountedOrigin: mountedOrigin, currentReceipt: currentReceipt,
                                                 operationCurrent: { operationCurrent(receipt, epoch: epoch) })
                    }
                } label: {
                    Label(AppLanguage.localized("View plans"), systemImage: "arrow.down.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .tint(AppTheme.accent)
                .disabled(store.isPurchasing || store.catalogIsLoading(for: receipt) || !operationCurrent(receipt, epoch: epoch))
                if operationSceneID == nil {
                    Text(AppLanguage.localized("Close this screen and try again."))
                        .font(.footnote)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                if store.catalogIsLoading(for: receipt) {
                    ProgressView(AppLanguage.localized("Loading App Store prices…"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if store.catalogWasRequested(for: receipt), !hasVisiblePlans(receipt) {
                    Text(AppLanguage.localized("Prices are unavailable. Connect to the App Store to see plans."))
                        .font(.footnote)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                if let msg = store.visibleStatus(for: receipt) {
                    Text(msg).font(.caption).foregroundStyle(AppTheme.accent)
                }
            }
            .padding(16)
        }
    }

    private func planCard<Content: View>(title: String, subtitle: String, icon: String,
                                         emphasized: Bool = false,
                                         @ViewBuilder content: @escaping () -> Content) -> some View {
        AppCard(borderColor: emphasized ? AppTheme.accent : AppTheme.border) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(10)
                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title2.bold())
                            .foregroundStyle(AppTheme.textPrimary)
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                content()
            }
            .padding(16)
        }
    }

    private func benefit(_ icon: String, _ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// The storefront, not a hardcoded SKU assumption, provides the actual
    /// billing amount and period. A malformed non-subscription row is hidden.
    private func subscriptionProduct(_ item: PlusProductId, receipt: PaywallAdultReceipt) -> Product? {
        guard let product = store.visibleProducts(for: receipt).first(where: { $0.id == item.rawValue }),
              product.type == .autoRenewable, let period = product.subscription?.subscriptionPeriod,
              period.value > 0 else { return nil }
        return product
    }

    private func hasVisiblePlans(_ receipt: PaywallAdultReceipt) -> Bool {
        let plans: [PlusProductId] = [.monthly, .yearly, .proMonthly, .proYearly] +
            (AdConfig.isEnabled ? [.adFreeMonthly, .adFreeYearly] : [])
        return plans.contains { subscriptionProduct($0, receipt: receipt) != nil }
    }

    @ViewBuilder
    private func purchaseRows(_ plans: [PlusProductId], receipt: PaywallAdultReceipt) -> some View {
        let epoch = operationEpoch
        ForEach(plans) { item in
            if let product = subscriptionProduct(item, receipt: receipt),
               let period = product.subscription?.subscriptionPeriod {
                let billing = period.formatted(product.subscriptionPeriodFormatStyle)
                Button {
                    guard operationCurrent(receipt, epoch: epoch) else { return }
                    Task {
                        await store.purchase(item, settings: settings, receipt: receipt, context: modelContext,
                                             mountedOrigin: mountedOrigin, currentReceipt: currentReceipt,
                                             operationCurrent: { operationCurrent(receipt, epoch: epoch) })
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(product.displayPrice)
                            .font(.title3.bold())
                        Text(String(format: AppLanguage.localized("Renews every %@"), billing))
                            .font(.subheadline)
                        Text(AppLanguage.localized("Subscribe"))
                            .font(.caption.weight(.semibold))
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.adaptiveBordered)
                .disabled(store.isPurchasing || store.catalogRequestInFlight || !operationCurrent(receipt, epoch: epoch) ||
                          !store.canPurchase(item, in: settings.studyPlan, adsRemoved: settings.adsRemoved))
            }
        }
    }
}
