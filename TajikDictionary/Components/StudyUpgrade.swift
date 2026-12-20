import SwiftUI

struct StudyUpgrade: View {
    @Environment(SettingsStore.self) private var settings
    @State private var showPlans = false
    let message: LocalizedStringKey
    let pro: Bool

    init(_ message: LocalizedStringKey, pro: Bool = false) {
        self.message = message
        self.pro = pro
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(pro ? "Jahon Pro" : "Jahon Plus", systemImage: "lock.fill")
                .font(.headline).foregroundStyle(AppTheme.accent)
            Text(message).font(.subheadline)
            if settings.activeProfile.isChild {
                Text("Ask a parent to manage subscriptions.").font(.caption)
            } else {
                Button("View plans") { showPlans = true }
                    .buttonStyle(.adaptiveBorderedProminent)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: $showPlans) { PlusPaywallSheetView() }
    }
}

struct StudyLockScreen: View {
    @Environment(\.dismiss) private var dismiss
    let message: LocalizedStringKey

    var body: some View {
        NavigationStack {
            StudyUpgrade(message).padding()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}
