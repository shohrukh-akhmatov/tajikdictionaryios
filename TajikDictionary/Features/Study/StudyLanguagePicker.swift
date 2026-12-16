import SwiftUI

/// Two-step "[Tajik | Uzbek | Russian] ⇄ partner" switch for the Learn screen's word trainer card.
/// Drives `SettingsStore.studyMode` (game, flashcards, placement test), never the dictionary mode.
/// Covers all five learning pairs: TJ⇄RU, TJ⇄EN, UZ⇄RU, UZ⇄EN, RU⇄EN.
struct StudyLanguagePicker: View {
    @Environment(SettingsStore.self) private var settings

    private static let bases: [Language] = [.tajik, .uzbek, .russian]

    private func partners(for base: Language) -> [DictionaryMode] {
        // English first so it stays the leading/default choice where available.
        let modes = DictionaryMode.allCases.filter { $0.base == base }
        return modes.sorted { lhs, rhs in
            if lhs.partner == .english { return true }
            if rhs.partner == .english { return false }
            return lhs.partner.rawValue < rhs.partner.rawValue
        }
    }

    var body: some View {
        @Bindable var settings = settings
        let currentBase = settings.studyMode.base
        VStack(alignment: .leading, spacing: 10) {
            Text(AppLanguage.localized("I speak"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            HStack(spacing: 8) {
                ForEach(Self.bases, id: \.self) { base in
                    let selected = currentBase == base
                    Button {
                        guard let first = partners(for: base).first else { return }
                        settings.studyMode = first
                    } label: {
                        Text(base.displayName)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(selected ? Color.white : AppTheme.textPrimary)
                            .background(
                                selected ? AppTheme.accent : AppTheme.cardSubtle,
                                in: Capsule()
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.adaptivePlain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(verbatim: "\(currentBase.displayName) ⇄")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            HStack(spacing: 10) {
                ForEach(partners(for: currentBase)) { mode in
                    let selected = settings.studyMode == mode
                    Button {
                        settings.studyMode = mode
                    } label: {
                        Text(mode.partner.displayName)
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(selected ? Color.white : AppTheme.textPrimary)
                            .background(
                                selected ? AppTheme.accent : AppTheme.cardSubtle,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.adaptivePlain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppLanguage.localized("Learning language"))
    }
}

/// Compact title-bar menu inside the game: shows the deck title and "TJ ⇄ RU ▾"; changing it restarts the round.
struct StudyLanguageMenu: View {
    let title: String

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker(AppLanguage.localized("Learning language"), selection: $settings.studyMode) {
                ForEach(DictionaryMode.allCases) { mode in
                    Text(verbatim: "\(mode.base.tag) ⇄ \(mode.partner.displayName)").tag(mode)
                }
            }
        } label: {
            VStack(spacing: 0) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                HStack(spacing: 3) {
                    Text(verbatim: "\(settings.studyMode.base.tag) ⇄ \(settings.studyMode.partner.tag)")
                    Image(systemName: "chevron.down")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            }
        }
        .accessibilityLabel(Text(verbatim: "\(title), \(AppLanguage.localized("Learning language")): \(settings.studyMode.base.displayName) ⇄ \(settings.studyMode.partner.displayName)"))
    }
}