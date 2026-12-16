import SwiftData
import SwiftUI

/// Persistent top-right header pill surfacing Coin balance + Profile ("You") across all top-level tabs.
struct HeaderProfileActions: View {
    @Environment(SettingsStore.self) private var settings
    @Query private var coinRecords: [CoinTransactionRecord]

    let onOpenYou: () -> Void
    @State private var showWallet = false

    private var coinBalance: Int {
        coinRecords
            .filter { $0.status != "reversed" && $0.status != "rejected" }
            .reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        if !settings.activeProfile.isChild {
            HStack(spacing: 8) {
                Button {
                    showWallet = true
                } label: {
                    Label("\(coinBalance)", systemImage: "dollarsign.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(AppTheme.accentAmber)
                }
                .buttonStyle(.adaptivePlain)

                Button(action: onOpenYou) {
                    Image(systemName: "person.crop.circle")
                        .font(.title3)
                        .foregroundStyle(AppTheme.textPrimary)
                }
                .buttonStyle(.adaptivePlain)
                .accessibilityLabel(AppLanguage.localized("You"))
            }
            .sheet(isPresented: $showWallet) {
                WalletSheetView()
            }
        }
    }
}
