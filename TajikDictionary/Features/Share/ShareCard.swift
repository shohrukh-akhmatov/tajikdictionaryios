import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Public links used on share cards and in share text.
enum AppLinks {
    static let downloadBaseURL = "https://jahon.web.app/download/"
    static let supportedDownloadLanguages: Set<String> = ["en", "tg", "ru", "uz"]
    static let hashtag = "#JahonApp"

    /// Download page URL localized to the device language, defaulting to Russian when unsupported.
    static func downloadURL(forLanguageCode code: String? = nil) -> URL {
        let raw = code ?? Locale.preferredLanguages.first ?? Locale.current.language.languageCode?.identifier ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let langPrefix = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let resolved = supportedDownloadLanguages.contains(langPrefix) ? langPrefix : "ru"
        return URL(string: "\(downloadBaseURL)?lang=\(resolved)")!
    }

    static var shareURL: URL { downloadURL() }

    static func challengeURL(code: String) -> URL {
        var components = URLComponents(url: downloadURL(), resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items.append(URLQueryItem(name: "c", value: code))
        components?.queryItems = items
        return components?.url ?? downloadURL()
    }

    static func challengeDeepLink(code: String) -> String {
        "zabonomuz://c/\(code)"
    }

    /// Host + path without scheme, for printing on the card ("jahon.web.app/download").
    static var displayURL: String { "jahon.web.app/download" }
}

struct ShareCardStat: Hashable, Sendable {
    let value: String
    let label: String
}

/// Everything a share card shows. Built from round results, duel results, placement results, streaks and badges.
struct ShareCardContent: Hashable, Sendable {
    var symbol: String
    var headline: String
    var subtitle: String?
    var stats: [ShareCardStat]
    var date: Date = Calendar.current.startOfDay(for: .now)
    var badge: String? = nil
    var tagline: String? = nil
    var customShareURL: URL? = nil

    var effectiveShareURL: URL { customShareURL ?? AppLinks.downloadURL() }

    /// Text that accompanies the image (many apps drop the image or the text, so both carry the link).
    var shareText: String {
        var lines = [headline]
        if let subtitle { lines.append(subtitle) }
        if !stats.isEmpty {
            lines.append(stats.map { "\($0.label): \($0.value)" }.joined(separator: " · "))
        }
        let cta = tagline ?? AppLanguage.localized("Download Jahon — offline dictionary, grammar & word duels")
        lines.append("\(cta) \(AppLinks.hashtag)")
        lines.append(effectiveShareURL.absoluteString)
        return lines.joined(separator: "\n")
    }
}

extension ShareCardContent {
    static func round(xp: Int, accuracy: Int, newWords: Int, streakDays: Int, cefr: String) -> ShareCardContent {
        var stats = [
            ShareCardStat(value: "+\(xp)", label: "XP"),
            ShareCardStat(value: "\(accuracy)%", label: AppLanguage.localized( "Accuracy")),
        ]
        if newWords > 0 { stats.append(ShareCardStat(value: "\(newWords)", label: AppLanguage.localized( "New words"))) }
        if streakDays > 0 { stats.append(ShareCardStat(value: "\(streakDays)", label: AppLanguage.localized( "Streak"))) }
        return ShareCardContent(
            symbol: "trophy.fill",
            headline: AppLanguage.localized( "Round complete!"),
            subtitle: AppLanguage.localized( "My Tajik level: \(cefr)"),
            stats: stats
        )
    }

    static func placement(_ result: PlacementResult) -> ShareCardContent {
        ShareCardContent(
            symbol: "graduationcap.fill",
            headline: AppLanguage.localized( "My Tajik level: \(result.cefrLevel.rawValue)"),
            subtitle: result.cefrLevel.title,
            stats: [
                ShareCardStat(value: "~\(result.estimatedKnownWords)", label: AppLanguage.localized( "Known words")),
                ShareCardStat(value: String(format: "%.0f%%", result.textRecognitionPercent), label: AppLanguage.localized( "Text recognized")),
                ShareCardStat(value: "\(result.correctCount)/\(result.totalCount)", label: AppLanguage.localized( "Score")),
            ]
        )
    }

    static func progress(_ summary: GamificationSummary) -> ShareCardContent {
        let headline = summary.currentStreakDays > 0
            ? AppLanguage.localized( "\(summary.currentStreakDays)-day streak!")
            : AppLanguage.localized( "My Tajik progress")
        return ShareCardContent(
            symbol: "flame.fill",
            headline: headline,
            subtitle: AppLanguage.localized( "Level \(summary.level) · \(summary.levelTitle)"),
            stats: [
                ShareCardStat(value: "\(summary.totalXp)", label: "XP"),
                ShareCardStat(value: "\(summary.masteredCount)", label: AppLanguage.localized( "Mastered")),
                ShareCardStat(value: "~\(summary.estimatedKnownWords)", label: AppLanguage.localized( "Known words")),
                ShareCardStat(value: summary.cefrLevel.rawValue, label: AppLanguage.localized( "Level")),
            ]
        )
    }

    static func badge(_ badge: AchievementBadge, summary: GamificationSummary) -> ShareCardContent {
        ShareCardContent(
            symbol: badge.systemImage,
            headline: AppLanguage.localized( "Achievement unlocked"),
            subtitle: "\(badge.title) — \(badge.subtitle)",
            stats: [
                ShareCardStat(value: "\(summary.totalXp)", label: "XP"),
                ShareCardStat(value: "\(summary.longestStreakDays)", label: AppLanguage.localized( "Best streak")),
            ]
        )
    }

    static func duelResult(
        won: Bool?,
        endReason: String,
        opponentLabel: String,
        language: String,
        turnSeconds: Int,
        totalWords: Int,
        longestWord: String,
        myWordsCount: Int
    ) -> ShareCardContent {
        let headline: String = switch won {
        case true: AppLanguage.localized("Duel Victory!")
        case false: AppLanguage.localized("Word-Chain Duel")
        default: endReason == "peer_dispute"
            ? AppLanguage.localized("Match Voided")
            : AppLanguage.localized("Duel Draw")
        }
        return ShareCardContent(
            symbol: "trophy.fill",
            headline: headline,
            subtitle: "vs \(opponentLabel) · \(turnSeconds)s/turn · \(language.uppercased())",
            stats: [
                ShareCardStat(value: "\(totalWords)", label: AppLanguage.localized("Words chained")),
                ShareCardStat(value: longestWord.isEmpty ? "—" : longestWord, label: AppLanguage.localized("Longest word")),
                ShareCardStat(value: "\(myWordsCount)", label: AppLanguage.localized("My words")),
                ShareCardStat(value: "\(turnSeconds)s", label: AppLanguage.localized("Turn time")),
            ],
            badge: "WORD-CHAIN DUEL · \(turnSeconds)S",
            tagline: AppLanguage.localized("Can you beat my word chain? Play on Jahon!"),
            customShareURL: AppLinks.downloadURL()
        )
    }
}

// MARK: - Card view (rendered off-screen, fixed light palette so it looks the same everywhere)

struct ShareCardView: View {
    static let size = CGSize(width: 360, height: 450)   // × 3 = 1080 × 1350 (4:5, fits Instagram/Telegram/WhatsApp)

    let content: ShareCardContent
    var qrCode: UIImage?

    private let deep = Color(red: 0.016, green: 0.224, blue: 0.157)    // #04392A
    private let accent = Color(red: 0.031, green: 0.463, blue: 0.325)  // #087653 (AppTheme.accent, light)
    private let mint = Color(red: 0.435, green: 0.847, blue: 0.675)    // #6FD8AC

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image("JahonLogo")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(.white.opacity(0.35), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(BrandConfig.appDisplayName)
                        .font(.system(size: 15, weight: .bold))
                    Text(AppLanguage.localized("Dictionary · Grammar · Duels"))
                        .font(.system(size: 10, weight: .medium))
                        .opacity(0.8)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(content.date.formatted(date: .abbreviated, time: .omitted))
                        .font(.system(size: 10, weight: .medium))
                        .opacity(0.75)
                    if let badge = content.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 8.5, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.18), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 18)

            Image(systemName: content.symbol)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.yellow)
                .padding(.bottom, 10)

            Text(content.headline)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            if let subtitle = content.subtitle {
                Text(subtitle)
                    .font(.system(size: 15, weight: .semibold))
                    .opacity(0.85)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 4)
            }

            Spacer(minLength: 16)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(content.stats.prefix(4), id: \.self) { stat in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stat.value)
                            .font(.system(size: 26, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(stat.label)
                            .font(.system(size: 11, weight: .semibold))
                            .opacity(0.8)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }

            Spacer(minLength: 16)

            Text(content.tagline ?? AppLanguage.localized("Offline dictionary, grammar & word duels"))
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(mint)
                .lineLimit(2)

            Spacer(minLength: 10)

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        ForEach([
                            AppLanguage.localized("Offline"),
                            AppLanguage.localized("Free"),
                            "iOS & Android"
                        ], id: \.self) { pill in
                            Text(pill)
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                    }
                    Text(AppLanguage.localized("Download Jahon"))
                        .font(.system(size: 12, weight: .bold))
                    Text(AppLinks.displayURL)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .opacity(0.85)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Spacer(minLength: 0)
                if let qrCode {
                    VStack(spacing: 3) {
                        Image(uiImage: qrCode)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 60, height: 60)
                        Text(AppLanguage.localized("SCAN TO DOWNLOAD"))
                            .font(.system(size: 6.5, weight: .heavy))
                            .foregroundStyle(Color(red: 0.06, green: 0.09, blue: 0.13))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(5)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(
            LinearGradient(colors: [accent, deep], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .environment(\.colorScheme, .light)
    }
}

// MARK: - Rendering & sharing

/// PNG payload for ShareLink (explicit PNG so messengers keep full quality).
struct ShareCardImage: Transferable {
    let png: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
            .suggestedFileName("jahon-result.png")
    }
}

@MainActor
enum ShareCardRenderer {
    static func render(_ content: ShareCardContent) -> (image: Image, payload: ShareCardImage)? {
        let renderer = ImageRenderer(content: ShareCardView(content: content, qrCode: qrCode(for: content.effectiveShareURL)))
        renderer.scale = 3
        renderer.proposedSize = ProposedViewSize(ShareCardView.size)
        guard let uiImage = renderer.uiImage, let png = uiImage.pngData() else { return nil }
        return (Image(uiImage: uiImage), ShareCardImage(png: png))
    }

    static func qrCode(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

enum ShareButtonStyle {
    case prominent
    case pill
    case compact
}

/// Share button: renders the card only when tapped, then shows a preview sheet with the system share button.
struct ShareCardButton: View {
    let content: ShareCardContent
    var title: String = AppLanguage.localized( "Share result")
    var prominent: Bool = false
    var style: ShareButtonStyle? = nil

    @State private var presented: ShareCardContent?

    private var resolvedStyle: ShareButtonStyle {
        if let style { return style }
        return prominent ? .prominent : .pill
    }

    var body: some View {
        Button {
            presented = content
        } label: {
            switch resolvedStyle {
            case .prominent:
                Label(title, systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .foregroundStyle(AppTheme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(AppTheme.accent, lineWidth: 1.5)
                    )
            case .pill:
                Label(title, systemImage: "square.and.arrow.up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(AppTheme.accent, in: Capsule())
            case .compact:
                Label(title, systemImage: "square.and.arrow.up")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(AppTheme.accent, in: Capsule())
            }
        }
        .buttonStyle(.adaptivePlain)
        .sheet(item: $presented) { content in
            ShareCardSheet(content: content)
        }
    }
}

extension ShareCardContent: Identifiable {
    var id: Int { hashValue }
}

/// Preview of the card plus a ShareLink that sends PNG + text (both carry the app link).
struct ShareCardSheet: View {
    let content: ShareCardContent

    @Environment(\.dismiss) private var dismiss
    @State private var rendered: (image: Image, payload: ShareCardImage)?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let rendered {
                    rendered.image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                        .padding(.horizontal, 24)
                        .accessibilityLabel(content.shareText)

                    ShareLink(
                        item: rendered.payload,
                        subject: Text(content.headline),
                        message: Text(content.shareText),
                        preview: SharePreview(content.headline, image: rendered.image)
                    ) {
                        Label(AppLanguage.localized( "Share"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal, 24)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLanguage.localized( "Close")) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .task {
            rendered = ShareCardRenderer.render(content)
        }
    }
}

#Preview("Round card") {
    ShareCardView(
        content: .round(xp: 84, accuracy: 92, newWords: 6, streakDays: 5, cefr: "A2"),
        qrCode: ShareCardRenderer.qrCode(for: AppLinks.shareURL)
    )
}
