import SwiftData
import SwiftUI

struct WalletSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \CoinTransactionRecord.createdAt, order: .reverse) private var transactions: [CoinTransactionRecord]
    @State private var passMessage: String?

    private var balance: Int {
        transactions.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "dollarsign.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(AppTheme.accentAmber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(balance) coins")
                                .font(.title2.bold())
                            Text(AppLanguage.localized("Earn coins by hitting weekly goals, delayed recall & qualified invites. Core learning is always free."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("Optional Coin Perks") {
                    Button {
                        if StoreKitManager.shared.redeem24hAdFreeWithCoins(settings: settings, context: modelContext) {
                            passMessage = "Ad-Free unlocked!"
                        } else {
                            passMessage = "Need 40 coins"
                        }
                    } label: {
                        Label(settings.adsRemovedEffective ? "Ad-Free Active ✓" : "24h Ad-Free Pass (40 coins)", systemImage: "nosign")
                    }
                    .disabled(settings.adsRemovedEffective || balance < 40)

                    if let passMessage {
                        Text(passMessage).font(.caption).foregroundStyle(AppTheme.accent)
                    }
                }

                Section("Recent activity") {
                    if transactions.isEmpty {
                        Text("Finish a practice round or invite a learner to see coin activity.")
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        ForEach(transactions) { tx in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(tx.reason).font(.subheadline.weight(.medium))
                                    Text(tx.kind).font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Text(tx.amount >= 0 ? "+\(tx.amount)" : "\(tx.amount)")
                                    .font(.headline.bold())
                                    .foregroundStyle(tx.amount >= 0 ? AppTheme.success : AppTheme.textSecondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("Coin Wallet"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
    }
}

struct ReferralSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @State private var summary: ReferralSummary?
    @State private var friendCode = ""
    @State private var statusMessage: String?

    private var activeCode: String {
        if let code = summary?.code, !code.isEmpty { return code }
        if !settings.referralCode.isEmpty { return settings.referralCode }
        let suffix = String(settings.installId.replacingOccurrences(of: "-", with: "").prefix(6)).uppercased()
        return "ZAB-\(suffix)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(AppLanguage.localized("Invite a Learner (30 + 30 Coins)")) {
                    Text(activeCode)
                        .font(.system(.title2, design: .monospaced).bold())
                    Text(AppLanguage.localized("You and your friend each receive 30 coins after they finish their first 5-prompt session. Raw link clicks earn 0 coins."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    if let summary {
                        Text("Qualified invites: \(summary.qualifiedCount) · Pending: \(summary.pendingCount)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                    ShareLink(item: "Learn Tajik, Uzbek, Russian & English offline with ZABONOMUZ! Use code \(activeCode): https://zabonomuz.app/invite/\(activeCode)") {
                        Label(AppLanguage.localized("Share"), systemImage: "square.and.arrow.up")
                    }
                }

                Section("Have a friend's invite code?") {
                    if !settings.referredByCode.isEmpty {
                        Text("Linked: \(settings.referredByCode) — finish 5 prompts to qualify.")
                            .foregroundStyle(AppTheme.success)
                    } else {
                        TextField("ZAB-XXXXXX", text: $friendCode)
                            .textInputAutocapitalization(.characters)
                        Button(AppLanguage.localized("Submit")) {
                            let clean = friendCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            guard clean.count >= 4, clean != activeCode else { return }
                            settings.referredByCode = clean
                            statusMessage = "Invite code linked! Complete 5 prompts to receive 30 coins."
                            Task {
                                _ = await SupabaseSyncClient.shared.trackReferralEvent(code: clean, actorInstallId: settings.installId, eventType: "pending_install")
                            }
                        }
                        .disabled(friendCode.trimmingCharacters(in: .whitespaces).count < 4)
                    }
                    if let statusMessage {
                        Text(statusMessage).font(.caption).foregroundStyle(AppTheme.accent)
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("Invite a Learner (30 + 30 Coins)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
        .task {
            if let remote = await SupabaseSyncClient.shared.getOrCreateReferralCode(installId: settings.installId), !remote.code.isEmpty {
                summary = remote
                settings.referralCode = remote.code
            } else if settings.referralCode.isEmpty {
                settings.referralCode = activeCode
            }
        }
    }
}

struct PlusPaywallSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @State private var store = StoreKitManager.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("ZABONOMUZ Plus"))
                            .font(.title2.bold())
                        Text(AppLanguage.localized("Zero ads, larger AI allowance, offline audio packs, exam packs & Family plan."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Label("Free forever: 100% offline dictionary & unlimited SRS", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(AppTheme.success)
                    }
                    .padding(.vertical, 4)
                }

                Section("Plans") {
                    ForEach(PlusProductId.allCases) { item in
                        let product = store.products.first(where: { $0.id == item.rawValue })
                        Button {
                            Task { await store.purchase(item, settings: settings) }
                        } label: {
                            HStack {
                                Text(product?.displayName ?? item.fallbackTitle)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Spacer()
                                Text(product?.displayPrice ?? item.fallbackPrice)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }
                        .disabled(store.isPurchasing || (item == .removeAds ? settings.adsRemoved : settings.plusActive))
                    }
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
            .navigationTitle(AppLanguage.localized("ZABONOMUZ Plus"))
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
}
