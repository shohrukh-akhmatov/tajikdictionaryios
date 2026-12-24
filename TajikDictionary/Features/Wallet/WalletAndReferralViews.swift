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
    private func retireReceipt() {
        if let mountedReceipt { store.retire(mountedReceipt) }
        mountedReceipt = nil
    }

    var body: some View {
        let renderedOwner = observedOwner
        let renderedPresentation = presentationID
        let receipt = currentReceipt()
        NavigationStack {
            if let receipt {
                List {
                    Section("Remove Ads") {
                        if AdConfig.isEnabled {
                            Text("Ad-free study on one profile.")
                            purchaseRows([.adFreeMonthly, .adFreeYearly], receipt: receipt)
                        } else {
                            Text("All plans are currently ad-free.")
                        }
                    }
                    Section("Jahon Plus") {
                        Label("Unlimited English grammar checks and tap-to-translate", systemImage: "text.book.closed")
                        Label("Writing Studio, written role-play and dictation", systemImage: "pencil")
                        purchaseRows([.monthly, .yearly], receipt: receipt)
                    }
                    Section("Jahon Pro") {
                        Text("Everything in Plus, with up to 3 learner profiles on this phone. Switch freely and keep progress separate.")
                        purchaseRows([.proMonthly, .proYearly], receipt: receipt)
                    }
                    Section("Free access") {
                        Text("Dictionary, basic lessons and vocabulary practice. Each day includes 3 English sentence checks and 20 reader translations.")
                        Label(AppLanguage.localized("Unit Test (75%)"), systemImage: "checkmark.circle")
                        Label(AppLanguage.localized("Level Test"), systemImage: "graduationcap")
                    }
                    Section {
                        // Catalog requests are explicit adult actions, never triggered by mounting the sheet.
                        Button(AppLanguage.localized("View plans")) {
                            guard currentReceipt() == receipt else { return }
                            Task {
                                await store.loadProducts(settings: settings, receipt: receipt, context: modelContext,
                                                         mountedOrigin: mountedOrigin, currentReceipt: currentReceipt)
                            }
                        }
                        .disabled(store.isPurchasing || store.catalogIsLoading(for: receipt))
                        if store.catalogIsLoading(for: receipt) {
                            ProgressView()
                        } else if store.catalogWasRequested(for: receipt), store.visibleProducts(for: receipt).isEmpty {
                            Text("Prices are unavailable. Connect to the App Store to see plans.")
                        }
                        if let msg = store.visibleStatus(for: receipt) {
                            Text(msg).font(.caption).foregroundStyle(AppTheme.accent)
                        }
                    }

                    Section {
                        Button(AppLanguage.localized("Restore purchases")) {
                            guard currentReceipt() == receipt else { return }
                            Task {
                                await store.restore(settings: settings, receipt: receipt, context: modelContext,
                                                    mountedOrigin: mountedOrigin, currentReceipt: currentReceipt)
                            }
                        }
                        .disabled(store.isPurchasing || store.catalogRequestInFlight)
                    }

                    Section {
                        Text("Payment is charged to your Apple ID account at confirmation of purchase. Subscriptions automatically renew unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in your App Store Account Settings.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button(AppLanguage.localized("Privacy Policy")) {
                            guard scenePhase == .active, UIApplication.shared.applicationState == .active,
                                  currentReceipt() == receipt else { return }
                            openURL(SettingsExternalDestination.privacyPolicy.url(language: settings.appLanguage))
                        }
                        Button(AppLanguage.localized("Terms of Use")) {
                            guard scenePhase == .active, UIApplication.shared.applicationState == .active,
                                  currentReceipt() == receipt else { return }
                            openURL(SettingsExternalDestination.termsOfUse.url(language: settings.appLanguage))
                        }
                    } header: {
                        Text("Subscription Terms")
                    }
                }
                .navigationTitle("Jahon plans")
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
                .navigationTitle("Jahon plans")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            // A retained child/stale sheet never upgrades its own authority on profile switch.
            if presentationID == nil { presentationID = upgradeAdmission?.request.receipt.id ?? UUID() }
            guard !didMount, let presentationID else { return }
            didMount = true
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
        .onChange(of: isPresented) { _, presented in
            if !presented {
                retireReceipt()
                presentationID = nil
            }
        }
    }

    @ViewBuilder
    private func purchaseRows(_ plans: [PlusProductId], receipt: PaywallAdultReceipt) -> some View {
        ForEach(plans) { item in
            if let product = store.visibleProducts(for: receipt).first(where: { $0.id == item.rawValue }) {
                let isYearly = item == .yearly || item == .proYearly || item == .adFreeYearly
                Button {
                    guard currentReceipt() == receipt else { return }
                    Task {
                        await store.purchase(item, settings: settings, receipt: receipt, context: modelContext,
                                             mountedOrigin: mountedOrigin, currentReceipt: currentReceipt)
                    }
                } label: {
                    HStack {
                        Text(isYearly ? "Yearly" : "Monthly")
                        Spacer()
                        Text(product.displayPrice).bold()
                        Text(isYearly ? "/year" : "/month")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(store.isPurchasing || store.catalogRequestInFlight || !store.canPurchase(item, in: settings.studyPlan, adsRemoved: settings.adsRemoved))
            }
        }
    }
}
