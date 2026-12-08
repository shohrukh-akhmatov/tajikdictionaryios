import SwiftUI

struct GrammarGuideView: View {
    private var letters: [(String, String, String)] {
        [
            ("Ғ ғ", "gh / г", AppLanguage.localized( "voiced uvular fricative: ғамгин")),
            ("Ӣ ӣ", "ī / и", AppLanguage.localized( "stressed long i at word ends: бинӣ, зиндагӣ")),
            ("Қ қ", "q / к", AppLanguage.localized( "deep uvular k from back of throat: қалам, вақт")),
            ("Ӯ ӯ", "ū / у", AppLanguage.localized( "rounded mid vowel: хӯрдан, кӯҳ, дӯст")),
            ("Ҳ ҳ", "h / х", AppLanguage.localized( "soft breathy h: ҳафта, шаҳр")),
            ("Ҷ ҷ", "j / ч", AppLanguage.localized( "English j in 'jam': ҷавоб, куҷо")),
        ]
    }

    private var patterns: [(String, String)] {
        [
            (
                AppLanguage.localized( "Plural: -ҳо / -он"),
                AppLanguage.localized( "китоб → китобҳо (books), дӯст → дӯстон (friends)")
            ),
            (
                AppLanguage.localized( "Ezafe: -и"),
                AppLanguage.localized( "хонаи калон (big house), китоби ман (my book)")
            ),
            (
                AppLanguage.localized( "Object marker: -ро"),
                AppLanguage.localized( "Дарро пӯшед. (Close the door.)")
            ),
            (
                AppLanguage.localized( "Present tense: ме- + stem + ending"),
                AppLanguage.localized( "рафтан → меравам (I go / am going)")
            ),
        ]
    }

    var body: some View {
        List {
            Section(AppLanguage.localized( "Tajik-specific letters")) {
                ForEach(letters, id: \.0) { letter, fold, desc in
                    HStack(spacing: 14) {
                        Text(letter)
                            .font(.title2.bold())
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 56, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fold).font(.headline)
                            Text(desc).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section(AppLanguage.localized( "Common grammar patterns")) {
                ForEach(patterns, id: \.0) { title, example in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text(example).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized( "Tajik Alphabet & Grammar"))
        .navigationBarTitleDisplayMode(.inline)
        .stickyBannerAd()
    }
}
