import SwiftUI

struct HeaderProfileActions: View {
    @Environment(SettingsStore.self) private var settings
    let onOpenYou: () -> Void

    var body: some View {
        if !settings.activeProfile.isChild {
            Button(action: onOpenYou) {
                Image(systemName: "person.crop.circle")
                    .font(.title3)
                    .foregroundStyle(AppTheme.textPrimary)
            }
            .buttonStyle(.adaptivePlain)
            .accessibilityLabel(AppLanguage.localized("You"))
        }
    }
}
