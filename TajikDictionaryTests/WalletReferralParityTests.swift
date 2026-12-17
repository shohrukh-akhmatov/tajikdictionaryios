import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class WalletReferralParityTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func openRepository() throws -> DictionaryRepository {
        let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite")
            ?? Self.repoRootURL.appendingPathComponent("shared/dist/dictionary.sqlite")
        return try DictionaryRepository(databaseURL: url)
    }

    private func loadLocalizableStrings() throws -> [String: Any] {
        let url = Self.repoRootURL.appendingPathComponent("TajikDictionary/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(root["strings"] as? [String: Any])
    }

    private func localizedValue(strings: [String: Any], key: String, locale: String) -> String? {
        guard let entry = strings[key] as? [String: Any],
              let localizations = entry["localizations"] as? [String: Any],
              let localeEntry = localizations[locale] as? [String: Any],
              let unit = localeEntry["stringUnit"] as? [String: Any],
              let value = unit["value"] as? String else {
            return nil
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - CORE-18: Referral Disclosure Parity (Inviter + Invitee + Rules across en, tg, ru, uz)

    func testCore18ReferralDisclosurePresentAndLocalizedAcrossAllLocales() throws {
        let strings = try loadLocalizableStrings()
        let locales = ["en", "tg", "ru", "uz"]
        let disclosure = ReferralDisclosure.default
        let remoteDefaults = RemoteEconomyConfig()

        XCTAssertEqual(disclosure.inviterRewardCoins, remoteDefaults.inviterRewardCoins)
        XCTAssertEqual(disclosure.inviteeRewardCoins, remoteDefaults.inviteeRewardCoins)
        XCTAssertEqual(disclosure.attributionWindowDays, remoteDefaults.attributionWindowDays)
        XCTAssertEqual(disclosure.monthlyReferralCap, remoteDefaults.monthlyReferralCap)
        XCTAssertEqual(disclosure.inviterRewardCoins, 30)
        XCTAssertEqual(disclosure.inviteeRewardCoins, 30)
        XCTAssertEqual(disclosure.requiredPrompts, 5)
        XCTAssertEqual(disclosure.attributionWindowDays, 14)
        XCTAssertEqual(disclosure.monthlyReferralCap, 5)

        let requiredKeys = [
            disclosure.titleKey,
            disclosure.inviterRuleKey,
            disclosure.qualificationWindowRuleKey,
            disclosure.inviteePreApplyRuleKey,
            "Have a friend's invite code?",
            "Qualified invites: %lld · Pending: %lld",
            "Linked: %@ — finish %lld/5 prompts within 14 days to receive 30 coins.",
            "Invite code linked! Complete 5 prompts within 14 days to receive 30 coins.",
            "Share",
            "Submit",
        ]

        for key in requiredKeys {
            for locale in locales {
                let value = localizedValue(strings: strings, key: key, locale: locale)
                XCTAssertNotNil(value, "Missing \(locale) localization for referral key: \(key)")
                XCTAssertFalse(value?.isEmpty ?? true, "Empty \(locale) localization for referral key: \(key)")
            }
        }

        // Verify numeric guarantees (30 coins, 5 prompts, 14 days, 5 monthly cap) are disclosed in every locale.
        for locale in locales {
            let inviterText = try XCTUnwrap(localizedValue(strings: strings, key: disclosure.inviterRuleKey, locale: locale))
            let windowText = try XCTUnwrap(localizedValue(strings: strings, key: disclosure.qualificationWindowRuleKey, locale: locale))
            let inviteeText = try XCTUnwrap(localizedValue(strings: strings, key: disclosure.inviteePreApplyRuleKey, locale: locale))

            XCTAssertTrue(inviterText.contains("30"), "Inviter disclosure missing 30-coin reward in \(locale)")
            XCTAssertTrue(inviterText.contains("5"), "Inviter disclosure missing 5-prompt rule in \(locale)")
            XCTAssertTrue(windowText.contains("14"), "Qualification window missing 14-day rule in \(locale)")
            XCTAssertTrue(windowText.contains("5"), "Qualification window missing monthly cap of 5 in \(locale)")
            XCTAssertTrue(inviteeText.contains("30"), "Invitee pre-apply disclosure missing 30-coin reward in \(locale)")
            XCTAssertTrue(inviteeText.contains("5"), "Invitee pre-apply disclosure missing 5-prompt rule in \(locale)")
            XCTAssertTrue(inviteeText.contains("14"), "Invitee pre-apply disclosure missing 14-day window in \(locale)")
        }
    }

    // MARK: - CORE-20: Wallet Balance, Pending Rewards/Referrals, Transaction History & Rules

    func testCore20WalletStateExposesBalancePendingReferralsHistoryAndRules() throws {
        let strings = try loadLocalizableStrings()
        let locales = ["en", "tg", "ru", "uz"]
        let walletKeys = [
            "Coin Wallet",
            "%lld coins",
            "Earn coins by hitting weekly goals, delayed recall & qualified invites. Core learning is always free.",
            "Pending rewards & referrals",
            "Pending sync: %lld coins",
            "No pending coin sync",
            "No pending rewards yet. Complete a practice round or invite a friend.",
            "Optional Coin Perks",
            "Hints 2 & 3 cost 5 coins during drills. Hint 1 and explanations are always free.",
            "24h Ad-Free Pass (40 coins)",
            "Ad-Free Active ✓",
            "Ad-Free unlocked!",
            "Need 40 coins",
            "Recent activity",
            "Finish a practice round or invite a learner to see coin activity.",
            "Pending",
            "Credited",
            "Rejected",
            "Reversed",
            "Rewards & Plus",
        ]

        for key in walletKeys {
            for locale in locales {
                let value = localizedValue(strings: strings, key: key, locale: locale)
                XCTAssertNotNil(value, "Missing \(locale) localization for wallet key: \(key)")
                XCTAssertFalse(value?.isEmpty ?? true, "Empty \(locale) localization for wallet key: \(key)")
            }
        }

        let transactions = [
            WalletTransactionSnapshot(id: "tx1", amount: 5, kind: "earn_learning_round", reason: "Completed practice round", status: "credited"),
            WalletTransactionSnapshot(id: "tx2", amount: 15, kind: "earn_learning_round", reason: "Weekly goal bonus", status: "pending"),
            WalletTransactionSnapshot(id: "tx3", amount: 10, kind: "earn_learning_round", reason: "Rejected entry", status: "rejected"),
            WalletTransactionSnapshot(id: "tx4", amount: 10, kind: "earn_learning_round", reason: "Reversed entry", status: "reversed"),
            WalletTransactionSnapshot(id: "tx5", amount: -5, kind: "spend_hint_2", reason: "Context hint", status: "credited"),
        ]
        let summary = ReferralSummary(code: "ZAB-ALICE1", balance: 15, qualifiedCount: 2, pendingCount: 1)

        let pendingState = WalletSummaryState.build(
            transactions: transactions,
            referralSummary: summary,
            referredByCode: "zab-friend",
            referralPromptCount: 2
        )

        XCTAssertEqual(pendingState.balance, 15)
        XCTAssertEqual(pendingState.pendingCoins, 15)
        XCTAssertEqual(pendingState.qualifiedReferralInvitesCount, 2)
        XCTAssertEqual(pendingState.pendingReferralInvitesCount, 1)
        XCTAssertEqual(pendingState.referredByCode, "ZAB-FRIEND")
        XCTAssertEqual(pendingState.referralPromptsCompleted, 2)
        XCTAssertTrue(pendingState.hasPendingInviteeReferral)
        XCTAssertEqual(pendingState.transactions.count, 5)
        XCTAssertFalse(pendingState.earningRuleKey.isEmpty)
        XCTAssertFalse(pendingState.redemptionRuleKey.isEmpty)
        XCTAssertFalse(pendingState.canRedeemAdFreePass(adsRemovedEffective: false))

        // Once 40+ coins are earned and ads are not already removed, the optional Ad-Free pass becomes redeemable;
        // once the referral bonus is credited, the invitee referral is no longer pending.
        let creditedReferralTransactions = transactions + [
            WalletTransactionSnapshot(id: "ref_ZAB-FRIEND", amount: 30, kind: "earn_referral", reason: "Referral welcome bonus", status: "credited")
        ]
        let settledState = WalletSummaryState.build(
            transactions: creditedReferralTransactions,
            referralSummary: summary,
            referredByCode: "ZAB-FRIEND",
            referralPromptCount: 5
        )
        XCTAssertEqual(settledState.balance, 45)
        XCTAssertFalse(settledState.hasPendingInviteeReferral)
        XCTAssertTrue(settledState.canRedeemAdFreePass(adsRemovedEffective: false))
        XCTAssertFalse(settledState.canRedeemAdFreePass(adsRemovedEffective: true))
    }

    // MARK: - CORE-21: Learning Coin Earning Works Without Any Referral

    @MainActor
    func testCore21CoinsEarnedThroughLearningWithoutReferrals() throws {
        let container = try ModelContainer(
            for: CoinTransactionRecord.self, DailyStudyLog.self, FlashcardProgress.self, FavoriteItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let suite = "tj.tajikdictionary.tests.core21.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)

        XCTAssertEqual(store.referralCode, "")
        XCTAssertEqual(store.referredByCode, "")

        let firstGranted = store.grantLearningCoins(
            amount: 5,
            kind: "earn_learning_round",
            reason: "Completed practice round",
            idempotencyKey: "round_test_1",
            context: context
        )
        XCTAssertTrue(firstGranted)

        // Idempotency prevents double-crediting the same round.
        let duplicateGranted = store.grantLearningCoins(
            amount: 5,
            kind: "earn_learning_round",
            reason: "Completed practice round",
            idempotencyKey: "round_test_1",
            context: context
        )
        XCTAssertFalse(duplicateGranted)

        let secondGranted = store.grantLearningCoins(
            amount: 5,
            kind: "earn_learning_round",
            reason: "Completed practice round",
            idempotencyKey: "round_test_2",
            context: context
        )
        XCTAssertTrue(secondGranted)

        let records = try context.fetch(FetchDescriptor<CoinTransactionRecord>())
        let state = WalletSummaryState.build(transactions: records.map(WalletTransactionSnapshot.init(record:)))
        XCTAssertEqual(state.balance, 10)
        XCTAssertEqual(state.pendingCoins, 10)
        XCTAssertTrue(records.allSatisfy { $0.kind == "earn_learning_round" })

        // Earned coins can optionally be spent without ever sharing a referral.
        XCTAssertTrue(store.spendCoins(amount: 5, kind: "spend_hint_2", reason: "Context hint", context: context))
        let afterSpend = try context.fetch(FetchDescriptor<CoinTransactionRecord>())
        let stateAfterSpend = WalletSummaryState.build(transactions: afterSpend.map(WalletTransactionSnapshot.init(record:)))
        XCTAssertEqual(stateAfterSpend.balance, 5)
    }

    // MARK: - CORE-23: Core Dictionary, Saved Vocab, Flashcards, and Word Game Accessible at 0 Coins

    @MainActor
    func testCore23CoreDictionarySavedVocabAndPracticeAccessibleAtZeroCoins() async throws {
        let container = try ModelContainer(
            for: CoinTransactionRecord.self, DailyStudyLog.self, FlashcardProgress.self, FavoriteItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let suite = "tj.tajikdictionary.tests.core23.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)

        // Confirm balance is strictly 0 and paid perks cannot be spent at 0 coins.
        let initialRecords = try context.fetch(FetchDescriptor<CoinTransactionRecord>())
        let initialWallet = WalletSummaryState.build(transactions: initialRecords.map(WalletTransactionSnapshot.init(record:)))
        XCTAssertEqual(initialWallet.balance, 0)
        XCTAssertFalse(initialWallet.canRedeemAdFreePass(adsRemovedEffective: false))
        XCTAssertFalse(store.spendCoins(amount: 5, kind: "spend_hint_2", reason: "Context hint", context: context))
        XCTAssertFalse(StoreKitManager.shared.redeem24hAdFreeWithCoins(settings: store, context: context))

        let repo = try openRepository()

        // 1. Core dictionary search works at 0 coins.
        let searchOutcome = try await repo.search(query: "об", mode: .tjEn)
        let entry = try XCTUnwrap(searchOutcome.results.first, "Dictionary search must remain accessible at 0 coins")

        // 2. Entry detail lookup works at 0 coins.
        let detail = try await repo.detail(id: entry.id, mode: .tjEn)
        XCTAssertNotNil(detail, "Entry detail must remain accessible at 0 coins")

        // 3. Saving favorites works at 0 coins.
        let favorite = FavoriteItem(entryId: entry.id, lang: entry.language.rawValue, headword: entry.headword, preview: entry.preview)
        context.insert(favorite)
        try context.save()
        let savedFavorites = try context.fetch(FetchDescriptor<FavoriteItem>())
        XCTAssertEqual(savedFavorites.map(\.entryId), [entry.id])

        // 4. Flashcard / SRS review works at 0 coins.
        store.recordAmbientReview(
            entryId: entry.id,
            lang: entry.language.rawValue,
            headword: entry.headword,
            preview: entry.preview,
            knewIt: true,
            context: context
        )
        let flashcards = try context.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(flashcards.count, 1)
        XCTAssertEqual(flashcards.first?.entryId, entry.id)
        XCTAssertGreaterThanOrEqual(flashcards.first?.repetitions ?? 0, 1)

        // 5. Core word-game practice & Tier 1 hint remain accessible at 0 coins; only Tiers 2 & 3 cost coins.
        let candidates = try await repo.learningCandidates(topic: nil, mode: .tjEn, limit: 30)
        XCTAssertFalse(candidates.isEmpty, "Learning candidates must be available at 0 coins")
        let selected = WordGameEngine.buildRoundQueue(candidates: candidates, progressById: [:], roundSize: 5)
        XCTAssertEqual(selected.count, 5)
        let roundItems = WordGameEngine.makeRoundItems(
            selected: selected,
            allPool: candidates,
            fallbackDistractors: ["water", "book", "house", "sun"],
            progressById: [:],
            studyMode: .tjEn
        )
        XCTAssertEqual(roundItems.count, 5)

        XCTAssertEqual(ProgressiveHintTier.category.coinCost, 0)
        XCTAssertEqual(ProgressiveHintTier.collocation.coinCost, 5)
        XCTAssertEqual(ProgressiveHintTier.form.coinCost, 5)
        let freeHint = ZeroWillpowerEngine.buildProgressiveHint(
            tier: .category,
            posLabel: roundItems[0].card.pos?.label,
            topic: roundItems[0].card.topic,
            contextSentence: nil,
            targetAnswer: roundItems[0].buildTarget
        )
        XCTAssertFalse(freeHint.isEmpty)
    }
}
