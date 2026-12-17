import SwiftData
import SwiftUI

struct WalletTransactionSnapshot: Identifiable, Equatable, Sendable {
    let id: String
    let amount: Int
    let kind: String
    let reason: String
    let status: String
    let createdAt: Date

    init(
        id: String,
        amount: Int,
        kind: String,
        reason: String,
        status: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.amount = amount
        self.kind = kind
        self.reason = reason
        self.status = status
        self.createdAt = createdAt
    }

    init(record: CoinTransactionRecord) {
        self.id = record.id
        self.amount = record.amount
        self.kind = record.kind
        self.reason = record.reason
        self.status = record.status
        self.createdAt = record.createdAt
    }
}

/// Pure view-state snapshot for the Coin Wallet (CORE-20), testable without SwiftUI hosting.
struct WalletSummaryState: Equatable, Sendable {
    static let adFreePassCost = 40
    static let hintTier2And3Cost = 5

    let balance: Int
    let pendingCoins: Int
    let pendingReferralInvitesCount: Int
    let qualifiedReferralInvitesCount: Int
    let referredByCode: String
    let referralPromptsCompleted: Int
    let hasPendingInviteeReferral: Bool
    let transactions: [WalletTransactionSnapshot]

    var earningRuleKey: String {
        "Earn coins by hitting weekly goals, delayed recall & qualified invites. Core learning is always free."
    }

    var redemptionRuleKey: String {
        "Hints 2 & 3 cost 5 coins during drills. Hint 1 and explanations are always free."
    }

    func canRedeemAdFreePass(adsRemovedEffective: Bool) -> Bool {
        !adsRemovedEffective && balance >= Self.adFreePassCost
    }

    static func build(
        transactions: [WalletTransactionSnapshot],
        referralSummary: ReferralSummary? = nil,
        referredByCode: String = "",
        referralPromptCount: Int = 0
    ) -> WalletSummaryState {
        let active = transactions.filter { $0.status != "reversed" && $0.status != "rejected" }
        let balance = active.reduce(0) { $0 + $1.amount }
        let pendingCoins = active
            .filter { $0.status == "pending" && $0.amount > 0 }
            .reduce(0) { $0 + $1.amount }
        let cleanReferredBy = referredByCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hasCreditedReferral = active.contains { $0.kind == "earn_referral" }
        let clampedPrompts = min(ReferralDisclosure.requiredPrompts, max(0, referralPromptCount))

        return WalletSummaryState(
            balance: balance,
            pendingCoins: pendingCoins,
            pendingReferralInvitesCount: max(0, referralSummary?.pendingCount ?? 0),
            qualifiedReferralInvitesCount: max(0, referralSummary?.qualifiedCount ?? 0),
            referredByCode: cleanReferredBy,
            referralPromptsCompleted: clampedPrompts,
            hasPendingInviteeReferral: !cleanReferredBy.isEmpty && !hasCreditedReferral,
            transactions: transactions
        )
    }
}

/// Shared referral disclosure parameters matching `RemoteEconomyConfig` defaults (CORE-18).
struct ReferralDisclosure: Equatable, Sendable {
    static let requiredPrompts = 5
    static let `default` = ReferralDisclosure(
        inviterRewardCoins: 30,
        inviteeRewardCoins: 30,
        requiredPrompts: requiredPrompts,
        attributionWindowDays: 14,
        monthlyReferralCap: 5
    )

    let inviterRewardCoins: Int
    let inviteeRewardCoins: Int
    let requiredPrompts: Int
    let attributionWindowDays: Int
    let monthlyReferralCap: Int

    var titleKey: String {
        "Invite a Learner (30 + 30 Coins)"
    }

    var inviterRuleKey: String {
        "You and your friend each receive 30 coins after they finish their first 5-prompt session. Raw link clicks earn 0 coins."
    }

    var qualificationWindowRuleKey: String {
        "Qualifies within 14 days · Up to 5 rewarded invites per month."
    }

    var inviteePreApplyRuleKey: String {
        "Enter a friend's code to receive 30 coins after completing 5 practice prompts within 14 days (up to 5 rewarded invites/month)."
    }
}

struct WalletSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \CoinTransactionRecord.createdAt, order: .reverse) private var transactions: [CoinTransactionRecord]
    @State private var passMessage: String?
    @State private var referralSummary: ReferralSummary?

    private var walletState: WalletSummaryState {
        WalletSummaryState.build(
            transactions: transactions.map(WalletTransactionSnapshot.init(record:)),
            referralSummary: referralSummary,
            referredByCode: settings.referredByCode,
            referralPromptCount: settings.referralPromptCount
        )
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
                            Text(AppLanguage.localized("\(walletState.balance) coins"))
                                .font(.title2.bold())
                            Text(AppLanguage.localized("Earn coins by hitting weekly goals, delayed recall & qualified invites. Core learning is always free."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section(AppLanguage.localized("Pending rewards & referrals")) {
                    if walletState.pendingCoins > 0 {
                        Label(
                            AppLanguage.localized("Pending sync: \(walletState.pendingCoins) coins"),
                            systemImage: "clock.arrow.circlepath"
                        )
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.accentAmber)
                    } else {
                        Text(AppLanguage.localized("No pending coin sync"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    if walletState.hasPendingInviteeReferral {
                        let code = walletState.referredByCode
                        let done = walletState.referralPromptsCompleted
                        Text(AppLanguage.localized("Linked: \(code) — finish \(done)/5 prompts within 14 days to receive 30 coins."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                    }

                    if let summary = referralSummary {
                        Text(AppLanguage.localized("Qualified invites: \(summary.qualifiedCount) · Pending: \(summary.pendingCount)"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                    } else if walletState.pendingCoins == 0 && !walletState.hasPendingInviteeReferral {
                        Text(AppLanguage.localized("No pending rewards yet. Complete a practice round or invite a friend."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Section(AppLanguage.localized("Optional Coin Perks")) {
                    Text(AppLanguage.localized("Hints 2 & 3 cost 5 coins during drills. Hint 1 and explanations are always free."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    Button {
                        if StoreKitManager.shared.redeem24hAdFreeWithCoins(settings: settings, context: modelContext) {
                            passMessage = AppLanguage.localized("Ad-Free unlocked!")
                        } else {
                            passMessage = AppLanguage.localized("Need 40 coins")
                        }
                    } label: {
                        Label(
                            AppLanguage.localized(settings.adsRemovedEffective ? "Ad-Free Active ✓" : "24h Ad-Free Pass (40 coins)"),
                            systemImage: "nosign"
                        )
                    }
                    .disabled(!walletState.canRedeemAdFreePass(adsRemovedEffective: settings.adsRemovedEffective))

                    if let passMessage {
                        Text(passMessage).font(.caption).foregroundStyle(AppTheme.accent)
                    }
                }

                Section(AppLanguage.localized("Recent activity")) {
                    if walletState.transactions.isEmpty {
                        Text(AppLanguage.localized("Finish a practice round or invite a learner to see coin activity."))
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        ForEach(walletState.transactions) { tx in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tx.reason).font(.subheadline.weight(.medium))
                                    HStack(spacing: 6) {
                                        Text(tx.kind).font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                        Text("·").font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                        Text(localizedStatus(tx.status))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(tx.status == "pending" ? AppTheme.accentAmber : AppTheme.textSecondary)
                                    }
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
        .task {
            if let remote = await SupabaseSyncClient.shared.getOrCreateReferralCode(installId: settings.installId) {
                referralSummary = remote
            }
        }
    }

    private func localizedStatus(_ raw: String) -> String {
        switch raw {
        case "pending": return AppLanguage.localized("Pending")
        case "credited": return AppLanguage.localized("Credited")
        case "rejected": return AppLanguage.localized("Rejected")
        case "reversed": return AppLanguage.localized("Reversed")
        default: return raw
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
                    Text(AppLanguage.localized("Qualifies within 14 days · Up to 5 rewarded invites per month."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    if let summary {
                        Text(AppLanguage.localized("Qualified invites: \(summary.qualifiedCount) · Pending: \(summary.pendingCount)"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                    ShareLink(item: "Learn Tajik, Uzbek, Russian & English offline with ZABONOMUZ! Use code \(activeCode): https://zabonomuz.app/invite/\(activeCode)") {
                        Label(AppLanguage.localized("Share"), systemImage: "square.and.arrow.up")
                    }
                }

                Section(AppLanguage.localized("Have a friend's invite code?")) {
                    Text(AppLanguage.localized("Enter a friend's code to receive 30 coins after completing 5 practice prompts within 14 days (up to 5 rewarded invites/month)."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    if !settings.referredByCode.isEmpty {
                        let code = settings.referredByCode
                        let done = min(ReferralDisclosure.requiredPrompts, max(0, settings.referralPromptCount))
                        Text(AppLanguage.localized("Linked: \(code) — finish \(done)/5 prompts within 14 days to receive 30 coins."))
                            .foregroundStyle(AppTheme.success)
                    } else {
                        let trimmedCode = friendCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                        TextField("ZAB-XXXXXX", text: $friendCode)
                            .textInputAutocapitalization(.characters)
                        Button(AppLanguage.localized("Submit")) {
                            guard trimmedCode.count >= 4, trimmedCode != activeCode else { return }
                            settings.referredByCode = trimmedCode
                            statusMessage = AppLanguage.localized("Invite code linked! Complete 5 prompts within 14 days to receive 30 coins.")
                            Task {
                                _ = await SupabaseSyncClient.shared.trackReferralEvent(code: trimmedCode, actorInstallId: settings.installId, eventType: "pending_install")
                            }
                        }
                        .disabled(trimmedCode.count < 4 || trimmedCode == activeCode)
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
