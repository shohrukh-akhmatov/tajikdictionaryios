import StoreKit
import SwiftUI

struct PlusPaywallSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @State private var store = StoreKitManager.shared

    var body: some View {
        NavigationStack {
            List {
                Section("Jahon Plus") {
                    Label("Unlimited English grammar checks and tap-to-translate", systemImage: "text.book.closed")
                    Label("Writing Studio, written role-play and dictation", systemImage: "pencil")
                    Label("Unit and level tests, exam packs and ad-free study", systemImage: "graduationcap")
                    purchaseRows([.monthly, .yearly])
                }
                Section("Jahon Pro") {
                    Text("Everything in Plus, with 5 in-depth English tutoring questions per day on this device.")
                    if LocalTutor.available {
                        purchaseRows([.proMonthly, .proYearly])
                    } else {
                        Text(LocalTutor.requirements).foregroundStyle(.secondary)
                    }
                }
                Section("Free access") {
                    Text("Dictionary, basic lessons and vocabulary practice. Each day includes 3 English sentence checks and 20 reader translations.")
                    if !settings.plusActive { purchaseRows([.removeAds]) }
                }
                if store.products.isEmpty {
                    Text("Prices are unavailable. Connect to the App Store to see plans.")
                }
                if let msg = store.statusMessage {
                    Section {
                        Text(msg).font(.caption).foregroundStyle(AppTheme.accent)
                    }
                }

                Section {
                    Button(AppLanguage.localized("Restore purchases")) {
                        Task { await store.restore(settings: settings) }
                    }
                }
            }
            .navigationTitle("Jahon plans")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
        .task {
            await store.loadProducts()
        }
    }

    @ViewBuilder
    private func purchaseRows(_ plans: [PlusProductId]) -> some View {
        ForEach(plans) { item in
            if let product = store.products.first(where: { $0.id == item.rawValue }) {
                Button {
                    Task { await store.purchase(item, settings: settings) }
                } label: {
                    HStack {
                        Text(product.displayName)
                        Spacer()
                        Text(product.displayPrice).bold()
                    }
                }
                .disabled(store.isPurchasing || settings.activeProfile.isChild ||
                          item.isUnlocked(in: settings.studyPlan, adsRemoved: settings.adsRemoved))
            }
        }
    }
}
