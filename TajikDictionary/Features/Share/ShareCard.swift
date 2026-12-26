import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftData
import UIKit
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

/// Visual theme of a share card (matches Android `ShareTheme`).
enum ShareTheme: String, CaseIterable, Hashable, Sendable, Identifiable {
    case emeraldPride
    case pamirMidnight
    case navruzSunrise

    var id: String { rawValue }

    var label: String {
        switch self {
        case .emeraldPride: AppLanguage.localized("Emerald")
        case .pamirMidnight: AppLanguage.localized("Pamir Night")
        case .navruzSunrise: AppLanguage.localized("Navruz")
        }
    }

    var stops: [Color] {
        switch self {
        case .emeraldPride:
            [
                Color(red: 0.039, green: 0.541, blue: 0.380), // #0A8A61
                Color(red: 0.027, green: 0.420, blue: 0.298), // #076B4C
                Color(red: 0.012, green: 0.169, blue: 0.122), // #032B1F
            ]
        case .pamirMidnight:
            [
                Color(red: 0.137, green: 0.165, blue: 0.302), // #232A4D
                Color(red: 0.082, green: 0.106, blue: 0.200), // #151B33
                Color(red: 0.035, green: 0.047, blue: 0.094), // #090C18
            ]
        case .navruzSunrise:
            [
                Color(red: 0.753, green: 0.329, blue: 0.153), // #C05427
                Color(red: 0.620, green: 0.231, blue: 0.122), // #9E3B1F
                Color(red: 0.176, green: 0.067, blue: 0.157), // #2D1128
            ]
        }
    }

    var accent: Color {
        switch self {
        case .pamirMidnight:
            Color(red: 0.435, green: 0.847, blue: 0.675) // #6FD8AC
        case .emeraldPride, .navruzSunrise:
            Color(red: 0.961, green: 0.769, blue: 0.318) // #F5C451
        }
    }

    var glowA: Color {
        switch self {
        case .emeraldPride: Color(red: 0.184, green: 0.749, blue: 0.557) // #2FBF8E
        case .pamirMidnight: Color(red: 0.435, green: 0.847, blue: 0.675) // #6FD8AC
        case .navruzSunrise: Color(red: 1.000, green: 0.541, blue: 0.314) // #FF8A50
        }
    }

    var glowB: Color {
        Color(red: 0.961, green: 0.769, blue: 0.318) // #F5C451
    }
}

/// Aspect ratio of a share card (matches Android `ShareFormat`, rendered at ×3 scale).
enum ShareFormat: String, CaseIterable, Hashable, Sendable, Identifiable {
    case feed
    case story

    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .feed: CGSize(width: 360, height: 450)   // × 3 = 1080 × 1350 (4:5 Post)
        case .story: CGSize(width: 360, height: 640)  // × 3 = 1080 × 1920 (9:16 Story)
        }
    }

    var label: String {
        switch self {
        case .feed: AppLanguage.localized("4:5 Post")
        case .story: AppLanguage.localized("9:16 Story")
        }
    }
}

struct ShareCardStat: Hashable, Sendable {
    let value: String
    let label: String
}

/// Unified share card payload used by round, placement, progress, badge, and duel results.
struct ShareCardContent: Hashable, Sendable {
    var symbol: String
    var headline: String
    var subtitle: String?
    var stats: [ShareCardStat]
    var date: Date = Calendar.current.startOfDay(for: .now)
    var badge: String? = nil
    var tagline: String? = nil
    var customShareURL: URL? = nil
    var theme: ShareTheme = .emeraldPride
    var format: ShareFormat = .feed

    var effectiveShareURL: URL { customShareURL ?? AppLinks.downloadURL() }

    func withTheme(_ theme: ShareTheme) -> ShareCardContent {
        var copy = self
        copy.theme = theme
        return copy
    }

    func withFormat(_ format: ShareFormat) -> ShareCardContent {
        var copy = self
        copy.format = format
        return copy
    }

    /// Text that accompanies the image (many apps drop the image or the text, so both carry the link).
    var shareText: String {
        var lines = [headline]
        if let subtitle { lines.append(subtitle) }
        if !stats.isEmpty {
            lines.append(stats.map { "\($0.label): \($0.value)" }.joined(separator: " · "))
        }
        let cta = tagline ?? AppLanguage.localized("Download Jahon — free offline dictionary, grammar & word duels")
        lines.append("\(cta) \(AppLinks.hashtag)")
        lines.append(effectiveShareURL.absoluteString)
        return lines.joined(separator: "\n")
    }
}

extension ShareCardContent {
    // Keep the legacy input compatible with current round callers, but never
    // present a vocabulary-derived level as measured language proficiency.
    static func round(xp: Int, accuracy: Int?, newWords: Int, streakDays: Int, cefr _: String) -> ShareCardContent {
        var stats = [ShareCardStat(value: "+\(xp)", label: "XP")]
        if let accuracy {
            stats.append(ShareCardStat(value: "\(accuracy)%", label: AppLanguage.localized("Accuracy")))
        }
        if newWords > 0 { stats.append(ShareCardStat(value: "\(newWords)", label: AppLanguage.localized("New words"))) }
        if streakDays > 0 { stats.append(ShareCardStat(value: "\(streakDays)", label: AppLanguage.localized("Streak"))) }
        return ShareCardContent(
            symbol: "trophy.fill",
            headline: AppLanguage.localized("Round complete!"),
            subtitle: nil,
            stats: stats,
            badge: AppLanguage.localized("ROUND")
        )
    }

    static func placement(_ result: PlacementResult) -> ShareCardContent {
        ShareCardContent(
            symbol: "graduationcap.fill",
            headline: AppLanguage.localized("My Tajik level: \(result.cefrLevel.rawValue)"),
            subtitle: result.cefrLevel.title,
            stats: [
                ShareCardStat(value: "~\(result.estimatedKnownWords)", label: AppLanguage.localized("Known words")),
                ShareCardStat(value: String(format: "%.0f%%", result.textRecognitionPercent), label: AppLanguage.localized("Text recognized")),
                ShareCardStat(value: "\(result.correctCount)/\(result.totalCount)", label: AppLanguage.localized("Score")),
            ],
            badge: AppLanguage.localized("LEVEL CHECK")
        )
    }

    static func progress(_ summary: GamificationSummary) -> ShareCardContent {
        let headline = summary.currentStreakDays > 0
            ? AppLanguage.localized("\(summary.currentStreakDays)-day streak!")
            : AppLanguage.localized("Progress")
        return ShareCardContent(
            symbol: "flame.fill",
            headline: headline,
            subtitle: nil,
            stats: [
                ShareCardStat(value: "\(summary.totalXp)", label: "XP"),
                ShareCardStat(value: "\(summary.masteredCount)", label: AppLanguage.localized("Mastered")),
                ShareCardStat(value: "\(summary.activeDaysCount)", label: AppLanguage.localized("Active days")),
                ShareCardStat(value: "\(summary.currentStreakDays)", label: AppLanguage.localized("Streak")),
            ],
            badge: AppLanguage.localized("PROGRESS")
        )
    }

    static func badge(_ badge: AchievementBadge, summary: GamificationSummary) -> ShareCardContent {
        ShareCardContent(
            symbol: badge.systemImage,
            headline: AppLanguage.localized("Achievement unlocked"),
            subtitle: "\(badge.title) — \(badge.subtitle)",
            stats: [
                ShareCardStat(value: "\(summary.totalXp)", label: "XP"),
                ShareCardStat(value: "\(summary.longestStreakDays)", label: AppLanguage.localized("Best streak")),
            ],
            badge: AppLanguage.localized("ACHIEVEMENT")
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
        myWordsCount: Int,
        usesChessBank: Bool = false
    ) -> ShareCardContent {
        let headline: String = switch won {
        case true: AppLanguage.localized("Duel Victory!")
        case false: AppLanguage.localized("Word-Chain Duel")
        default: endReason == "peer_dispute"
            ? AppLanguage.localized("Match Voided")
            : AppLanguage.localized("Duel Draw")
        }
        let subtitle = String(
            format: AppLanguage.localized(usesChessBank ? "vs %@ · %ds/player · %@" : "vs %@ · %ds/turn · %@"),
            opponentLabel,
            turnSeconds,
            language.uppercased()
        )
        let badge = String(format: AppLanguage.localized(usesChessBank ? "WORD-CHAIN DUEL · %dS EACH" : "WORD-CHAIN DUEL · %dS"), turnSeconds)
        return ShareCardContent(
            symbol: "trophy.fill",
            headline: headline,
            subtitle: subtitle,
            stats: [
                ShareCardStat(value: "\(totalWords)", label: AppLanguage.localized("Words chained")),
                ShareCardStat(value: longestWord.isEmpty ? "—" : longestWord, label: AppLanguage.localized("Longest word")),
                ShareCardStat(value: "\(myWordsCount)", label: AppLanguage.localized("My words")),
                ShareCardStat(value: "\(turnSeconds)s", label: AppLanguage.localized(usesChessBank ? "Time per player" : "Turn time")),
            ],
            badge: badge,
            tagline: AppLanguage.localized("Can you beat my word chain? Play on Jahon!"),
            customShareURL: AppLinks.downloadURL()
        )
    }
}

// MARK: - Unified card view (rendered off-screen at ×3 for Instagram/Telegram/WhatsApp)

struct ShareCardView: View {
    static let size = ShareFormat.feed.size

    let content: ShareCardContent
    var qrCode: UIImage?

    private var theme: ShareTheme { content.theme }
    private var isStory: Bool { content.format == .story }
    private var cardSize: CGSize { content.format.size }

    var body: some View {
        ZStack {
            backdropLayer
            latticeLayer

            VStack(alignment: .leading, spacing: 0) {
                headerView

                Spacer(minLength: isStory ? 28 : 14)

                heroSection

                Spacer(minLength: isStory ? 26 : 14)

                statsGrid

                if let tagline = content.tagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.accent)
                        .lineLimit(2)
                        .minimumScaleFactor(0.78)
                        .padding(.top, isStory ? 18 : 10)
                }

                Spacer(minLength: isStory ? 28 : 12)

                footerDock
            }
            .padding(21)
        }
        .foregroundStyle(.white)
        .frame(width: cardSize.width, height: cardSize.height)
        .clipped()
        .environment(\.colorScheme, .light)
    }

    private var backdropLayer: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: theme.stops[0], location: 0.0),
                    .init(color: theme.stops[1], location: 0.55),
                    .init(color: theme.stops[2], location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [theme.glowA.opacity(0.28), .clear],
                center: UnitPoint(x: 0.92, y: 0.06),
                startRadius: 0,
                endRadius: cardSize.width * 0.62
            )
            RadialGradient(
                colors: [theme.glowB.opacity(0.18), .clear],
                center: UnitPoint(x: 0.06, y: 0.94),
                startRadius: 0,
                endRadius: cardSize.width * 0.55
            )
        }
    }

    private var latticeLayer: some View {
        Canvas { context, size in
            let cell: CGFloat = 26
            let half = cell / 2
            var row = 0
            var top: CGFloat = -cell
            let lineColor = Color.white.opacity(0.055)
            while top < size.height + cell {
                let offset: CGFloat = row.isMultiple(of: 2) ? 0 : half
                var left: CGFloat = -cell + offset
                while left < size.width + cell {
                    var path = Path()
                    path.move(to: CGPoint(x: left + half, y: top))
                    path.addLine(to: CGPoint(x: left + cell, y: top + half))
                    path.addLine(to: CGPoint(x: left + half, y: top + cell))
                    path.addLine(to: CGPoint(x: left, y: top + half))
                    path.closeSubpath()
                    context.stroke(path, with: .color(lineColor), lineWidth: 0.6)
                    left += cell
                }
                top += half
                row += 1
            }

            var big = Path()
            big.move(to: CGPoint(x: size.width / 2, y: size.height * 0.10))
            big.addLine(to: CGPoint(x: size.width * 0.94, y: size.height * 0.50))
            big.addLine(to: CGPoint(x: size.width / 2, y: size.height * 0.90))
            big.addLine(to: CGPoint(x: size.width * 0.06, y: size.height * 0.50))
            big.closeSubpath()
            context.stroke(big, with: .color(.white.opacity(0.05)), lineWidth: 0.9)
        }
        .allowsHitTesting(false)
    }

    private var headerView: some View {
        HStack(alignment: .center, spacing: 10) {
            Image("JahonLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(.white.opacity(0.32), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(BrandConfig.appDisplayName)
                    .font(.system(size: 15, weight: .bold))
                Text(AppLanguage.localized("Dictionary · Grammar · Duels"))
                    .font(.system(size: 9.5, weight: .medium))
                    .opacity(0.78)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 4) {
                Text(content.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 9.5, weight: .medium))
                    .opacity(0.76)
                if let badge = content.badge, !badge.isEmpty {
                    Text(badge.uppercased())
                        .font(.system(size: 7.5, weight: .heavy))
                        .tracking(0.4)
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(theme.accent.opacity(0.15), in: Capsule())
                        .overlay(Capsule().stroke(theme.accent.opacity(0.48), lineWidth: 0.8))
                }
            }
        }
    }

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(theme.accent.opacity(0.16))
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(.white.opacity(0.08))
                Image(systemName: content.symbol)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(theme.accent)
            }
            .frame(width: 42, height: 42)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(theme.accent.opacity(0.55), lineWidth: 1)
            )
            .padding(.bottom, 10)

            Text(content.headline)
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.58)

            if let subtitle = content.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .opacity(0.84)
                    .lineLimit(2)
                    .minimumScaleFactor(0.72)
                    .padding(.top, 4)
            }
        }
    }

    private var statsGrid: some View {
        let stats = Array(content.stats.prefix(4))
        return VStack(spacing: 8) {
            ForEach(stride(from: 0, to: stats.count, by: 2).map { $0 }, id: \.self) { rowStart in
                HStack(spacing: 8) {
                    statTile(stats[rowStart])
                    if rowStart + 1 < stats.count {
                        statTile(stats[rowStart + 1])
                    }
                }
            }
        }
    }

    private func statTile(_ stat: ShareCardStat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stat.value)
                .font(.system(size: isStory ? 26 : 23, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
            Text(stat.label)
                .font(.system(size: 9.5, weight: .semibold))
                .opacity(0.78)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, isStory ? 13 : 10)
        .background(
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(.black.opacity(0.14))
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(.white.opacity(0.10))
                LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 1)
                    .padding(.horizontal, 10)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(.white.opacity(0.22), lineWidth: 0.7)
        )
    }

    private var footerDock: some View {
        let pills = [
            AppLanguage.localized("100% Offline"),
            AppLanguage.localized("Free"),
            AppLanguage.localized("iOS & Android"),
        ]
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(pills, id: \.self) { pill in
                        Text(pill)
                            .font(.system(size: 7.5, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.6))
                    }
                }
                Text(AppLanguage.localized("Download Jahon"))
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(AppLinks.displayURL)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .opacity(0.78)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }

            Spacer(minLength: 0)

            if let qrCode {
                VStack(spacing: 3) {
                    Image(uiImage: qrCode)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 52, height: 52)
                    Text(AppLanguage.localized("SCAN TO DOWNLOAD"))
                        .font(.system(size: 5.5, weight: .heavy))
                        .tracking(0.2)
                        .foregroundStyle(Color(red: 0.06, green: 0.09, blue: 0.13))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: 56)
                }
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 5)
                .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(.black.opacity(0.26))
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(.white.opacity(0.07))
                LinearGradient(colors: [.white.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 1)
                    .padding(.horizontal, 12)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(.white.opacity(0.20), lineWidth: 0.8)
        )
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

/// The same immutable UIKit bitmap supplies preview and the native sheet.
struct ShareCardRenderedImage {
    let id: UUID
    let image: UIImage
}

@MainActor
enum ShareCardRenderer {
    // Reuse the expensive context, not QR or per-user rendered images.
    private static let qrContext = CIContext(options: [.cacheIntermediates: false])

    static func render(_ content: ShareCardContent, id: UUID) -> ShareCardRenderedImage? {
        let renderer = ImageRenderer(content: ShareCardView(content: content, qrCode: qrCode(for: content.effectiveShareURL)))
        renderer.scale = 3
        renderer.proposedSize = ProposedViewSize(content.format.size)
        guard let uiImage = renderer.uiImage else { return nil }
        return ShareCardRenderedImage(id: id, image: uiImage)
    }

    static func qrCode(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = qrContext.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

enum ShareButtonStyle {
    case prominent
    case pill
    case compact
}

/// A local owner witness for external share. This does not authorize a
/// child's outbound action: the existing generic share sheet has no trusted
/// ParentGate grant, so it fails closed for child and ambiguous fallback
/// profiles. An untouched default adult requires actual absence of both raw
/// registry keys plus the exact mounted owner/store receipt.
enum ShareCardOwnerAuthority {
    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?) -> WordGameLaunchOrigin? {
        guard let origin = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin) else { return nil }
        let observation = settings.qualifiedStoreRegistrationObservation()
        if let registry = QualifiedStorePathAdmission.registeredIdentities(observation) {
            guard registry.active.id.utf8.elementsEqual(origin.owner.profileID.utf8),
                  registry.active.role == origin.owner.kind.rawValue,
                  registry.active.createdAtMs == origin.owner.createdAtMs else { return nil }
            return origin
        }
        // Match SettingsStore.profileManagementFrame() for an untouched fresh install
        // where defaults have not yet persisted the default adult profile keys.
        guard settings.hasUntouchedDefaultAdultProfileRegistry(),
              origin.owner.profileID.utf8.elementsEqual(LearnerProfile.defaultProfileId.utf8),
              origin.owner.kind == .adult,
              origin.owner.createdAtMs == 0 else { return nil }
        return origin
    }

    static func allows(expected: WordGameLaunchOrigin?, observed: WordGameLaunchOrigin?, visible: Bool) -> Bool {
        guard visible, let expected, let observed,
              expected.owner.kind == .adult, observed.owner.kind == .adult else { return false }
        return expected == observed
    }
}

/// Replace static ShareLink payloads with a last-moment owner check at native
/// controller creation. Once an adult explicitly hands the payload to the OS,
/// downstream system-share behavior is outside app control.
struct ShareCardActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    let current: @MainActor () -> Bool

    func makeUIViewController(context: Context) -> UIViewController {
        guard UIApplication.shared.applicationState == .active, current() else { return UIViewController() }
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

private struct ShareCardPreviewRequest: Identifiable {
    let id = UUID()
    let origin: WordGameLaunchOrigin
    let content: ShareCardContent
}

/// Text-only shares use the same fail-closed, mounted first-owner gate.
/// This keeps ordinary dictionary, CSV and friend-link share controls from
/// bypassing the card sheet's restriction.
struct OwnerGatedTextShareButton<Label: View>: View {
    let text: String
    let label: () -> Label

    init(text: String, @ViewBuilder label: @escaping () -> Label) {
        self.text = text
        self.label = label
    }

    private struct Request: Identifiable {
        let id = UUID()
        let owner: WordGameLaunchOrigin
        let text: String
    }
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var firstOwner: WordGameLaunchOrigin?
    @State private var bound = false
    @State private var retired = false
    @State private var visible = false
    @State private var request: Request?

    private var observed: WordGameLaunchOrigin? {
        ShareCardOwnerAuthority.capture(settings: settings, context: context, mountedOrigin: mountedOrigin)
    }
    private var canShare: Bool {
        ShareCardOwnerAuthority.allows(expected: firstOwner, observed: observed,
            visible: bound && visible && !retired && scenePhase == .active)
    }
    private func stillCurrent(_ expected: Request) -> Bool {
        canShare && request?.id == expected.id && firstOwner == expected.owner && text == expected.text
    }

    var body: some View {
        Group {
            if canShare {
                Button {
                    guard canShare, let firstOwner, request == nil else { return }
                    request = Request(owner: firstOwner, text: text)
                } label: { label() }
            } else {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onAppear {
            if !bound { firstOwner = observed; bound = true }
            visible = true
        }
        .onDisappear { visible = false; request = nil }
        .onChange(of: observed) { _, next in
            if bound && next != firstOwner { retired = true; request = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { request = nil }
        }
        .onChange(of: text) { _, _ in request = nil }
        .sheet(item: $request) { expected in
            ShareCardActivitySheet(items: [expected.text], current: { stillCurrent(expected) })
                .id(expected.id)
        }
    }
}

/// Share button: renders only when tapped, with an owner-bound preview and native share action.
struct ShareCardButton: View {
    let content: ShareCardContent
    var title: String = AppLanguage.localized("Share result")
    var prominent: Bool = false
    var style: ShareButtonStyle? = nil

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var presented: ShareCardPreviewRequest?
    @State private var firstOwner: WordGameLaunchOrigin?
    @State private var bound = false
    @State private var retired = false
    @State private var visible = false

    private var observed: WordGameLaunchOrigin? {
        ShareCardOwnerAuthority.capture(settings: settings, context: context, mountedOrigin: mountedOrigin)
    }
    private var canShare: Bool {
        ShareCardOwnerAuthority.allows(expected: firstOwner, observed: observed,
            visible: bound && visible && !retired && scenePhase == .active)
    }
    private func stillCurrent(_ request: ShareCardPreviewRequest) -> Bool {
        canShare && presented?.id == request.id && firstOwner == request.origin && content == request.content
    }

    private var resolvedStyle: ShareButtonStyle {
        if let style { return style }
        return prominent ? .prominent : .pill
    }

    var body: some View {
        Group {
            if canShare {
        Button {
            guard canShare, let firstOwner, presented == nil else { return }
            presented = ShareCardPreviewRequest(origin: firstOwner, content: content)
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
            } else {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onAppear {
            if !bound { firstOwner = observed; bound = true }
            visible = true
        }
        .onDisappear { visible = false; presented = nil }
        .onChange(of: observed) { _, next in
            if bound && next != firstOwner { retired = true; presented = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { presented = nil }
        }
        .onChange(of: content) { _, _ in presented = nil }
        .sheet(item: $presented) { request in
            ShareCardSheet(content: request.content, owner: request.origin, current: { stillCurrent(request) })
                .id(request.id)
        }
    }
}

extension ShareCardContent: Identifiable {
    var id: Int { hashValue }
}

/// One exact preview attempt. The owner comes from the original share
/// button receipt; changing format/theme or explicitly retrying rotates it.
struct ShareCardRenderReceipt: Equatable {
    let owner: WordGameLaunchOrigin
    let visit: UUID
    let revision: UUID
    let content: ShareCardContent
}

struct ShareCardRenderState {
    enum Status: Equatable { case idle, loading, ready, failed }
    private(set) var receipt: ShareCardRenderReceipt?
    private var status = Status.idle
    private var renderID: UUID?

    func status(for expected: ShareCardRenderReceipt) -> Status {
        receipt == expected ? status : .idle
    }

    mutating func begin(_ expected: ShareCardRenderReceipt, current: ShareCardRenderReceipt?) -> UUID? {
        guard current == expected, receipt != expected || status == .idle else { return nil }
        receipt = expected
        status = .loading
        let id = UUID()
        renderID = id
        return id
    }

    func isRendering(_ id: UUID, for expected: ShareCardRenderReceipt, current: ShareCardRenderReceipt?) -> Bool {
        current == expected && receipt == expected && status == .loading && renderID == id
    }

    mutating func finish(_ expected: ShareCardRenderReceipt, current: ShareCardRenderReceipt?,
                         id: UUID, rendered: Bool, cancelled: Bool) -> Bool {
        guard isRendering(id, for: expected, current: current) else { return false }
        status = rendered && !cancelled ? .ready : .failed
        return true
    }

    func admitsImage(_ id: UUID, for expected: ShareCardRenderReceipt,
                    current: ShareCardRenderReceipt?) -> Bool {
        current == expected && receipt == expected && status == .ready && renderID == id
    }

    mutating func retire() {
        receipt = nil
        renderID = nil
        status = .idle
    }
}

/// Preview of the card plus format/theme controls; external handoff checks
/// both the original owner and the exact rendered format/theme at allocation.
private struct ShareCardSheet: View {
    let content: ShareCardContent
    let owner: WordGameLaunchOrigin
    let current: @MainActor () -> Bool

    private struct NativeRequest: Identifiable {
        let id = UUID()
        let receipt: ShareCardRenderReceipt
        let renderID: UUID
        let image: UIImage
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTheme: ShareTheme
    @State private var selectedFormat: ShareFormat
    @State private var rendered: ShareCardRenderedImage?
    @State private var renderState = ShareCardRenderState()
    @State private var nativeRequest: NativeRequest?
    @State private var visible = false
    @State private var renderVisit: UUID?
    @State private var renderRevision = UUID()

    init(content: ShareCardContent, owner: WordGameLaunchOrigin, current: @escaping @MainActor () -> Bool) {
        self.content = content
        self.owner = owner
        self.current = current
        _selectedTheme = State(initialValue: content.theme)
        _selectedFormat = State(initialValue: content.format)
    }

    private var effectiveContent: ShareCardContent {
        content.withTheme(selectedTheme).withFormat(selectedFormat)
    }

    private var currentRenderReceipt: ShareCardRenderReceipt? {
        guard visible, let visit = renderVisit, current(), scenePhase == .active,
              UIApplication.shared.applicationState == .active else { return nil }
        return .init(owner: owner, visit: visit, revision: renderRevision, content: effectiveContent)
    }

    private func retireRender(endVisit: Bool = false) {
        if endVisit { renderVisit = nil }
        renderRevision = UUID()
        renderState.retire()
        rendered = nil
        nativeRequest = nil
    }

    private func retry(_ expected: ShareCardRenderReceipt) {
        guard currentRenderReceipt == expected, renderState.status(for: expected) == .failed else { return }
        retireRender()
    }

    var body: some View {
        let receipt = currentRenderReceipt
        return NavigationStack {
            VStack(spacing: 16) {
                formatPicker

                Group {
                    if let receipt {
                        switch renderState.status(for: receipt) {
                        case .ready:
                            if let rendered, renderState.admitsImage(rendered.id, for: receipt, current: currentRenderReceipt) {
                                Image(uiImage: rendered.image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 420)
                                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                    .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
                                    .padding(.horizontal, 24)
                                    .accessibilityLabel(receipt.content.shareText)
                            }
                        case .failed:
                            VStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.title)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .accessibilityHidden(true)
                                Button {
                                    retry(receipt)
                                } label: {
                                    Label(AppLanguage.localized("Try again"), systemImage: "arrow.clockwise")
                                }
                                .buttonStyle(.adaptiveBordered)
                            }
                            .frame(maxWidth: .infinity, minHeight: 240)
                        case .idle, .loading:
                            ProgressView()
                                .frame(height: 360)
                        }
                    } else {
                        Text(AppLanguage.localized("Close this screen and try again."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(24)
                    }
                }

                themePicker

                if let receipt, let rendered,
                   renderState.admitsImage(rendered.id, for: receipt, current: currentRenderReceipt) {
                    Button {
                        guard renderState.admitsImage(rendered.id, for: receipt, current: currentRenderReceipt),
                              nativeRequest == nil, self.rendered?.id == rendered.id,
                              self.rendered?.image === rendered.image else { return }
                        nativeRequest = NativeRequest(receipt: receipt, renderID: rendered.id, image: rendered.image)
                    } label: {
                        Label(AppLanguage.localized("Share"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal, 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(AppTheme.background)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLanguage.localized("Close")) {
                        visible = false
                        retireRender(endVisit: true)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            visible = true
            if renderVisit == nil, current(), scenePhase == .active,
               UIApplication.shared.applicationState == .active {
                renderVisit = UUID()
            }
        }
        .onDisappear {
            visible = false
            retireRender(endVisit: true)
        }
        .onChange(of: current()) { _, admitted in
            if !admitted { retireRender(endVisit: true) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireRender(endVisit: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireRender(endVisit: true)
        }
        .task(id: receipt) {
            guard let receipt, !Task.isCancelled,
                  let id = renderState.begin(receipt, current: currentRenderReceipt) else { return }
            rendered = nil
            nativeRequest = nil
            // Let SwiftUI display the loading state before the required
            // main-actor render. Yield is cooperative, not a timing delay.
            await Task.yield()
            guard !Task.isCancelled,
                  renderState.isRendering(id, for: receipt, current: currentRenderReceipt) else {
                _ = renderState.finish(receipt, current: currentRenderReceipt, id: id, rendered: false, cancelled: true)
                return
            }
            let result = ShareCardRenderer.render(receipt.content, id: id)
            guard renderState.finish(receipt, current: currentRenderReceipt,
                                     id: id, rendered: result?.id == id, cancelled: Task.isCancelled) else { return }
            if renderState.status(for: receipt) == .ready {
                rendered = result
            }
        }
        .sheet(item: $nativeRequest) { request in
            if currentRenderReceipt == request.receipt {
                ShareCardActivitySheet(items: [request.image, request.receipt.content.shareText], current: {
                    currentRenderReceipt == request.receipt &&
                        nativeRequest?.id == request.id &&
                        renderState.admitsImage(request.renderID, for: request.receipt, current: currentRenderReceipt) &&
                        rendered?.id == request.renderID && rendered?.image === request.image
                }).id(request.id)
            } else {
                Text(AppLanguage.localized("Close this screen and try again."))
                    .padding()
            }
        }
    }

    private var formatPicker: some View {
        HStack(spacing: 8) {
            ForEach(ShareFormat.allCases) { format in
                formatChip(for: format)
            }
        }
        .padding(.top, 4)
    }

    private func formatChip(for format: ShareFormat) -> some View {
        let isSelected = selectedFormat == format
        return Button {
            guard currentRenderReceipt != nil, format != selectedFormat else { return }
            retireRender()
            selectedFormat = format
        } label: {
            Text(format.label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isSelected ? Color.white : AppTheme.textSecondary)
                .background(isSelected ? AppTheme.accent : AppTheme.cardSubtle, in: Capsule())
        }
        .buttonStyle(.adaptivePlain)
    }

    private var themePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ShareTheme.allCases) { theme in
                    themeChip(for: theme)
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private func themeChip(for theme: ShareTheme) -> some View {
        let isSelected = selectedTheme == theme
        let swatch = LinearGradient(
            colors: [theme.stops[0], theme.stops[2]],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        return Button {
            guard currentRenderReceipt != nil, theme != selectedTheme else { return }
            retireRender()
            selectedTheme = theme
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(swatch)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
                Text(theme.label)
                    .font(.caption.weight(isSelected ? .bold : .medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .foregroundStyle(AppTheme.textPrimary)
            .background(isSelected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
            .overlay(Capsule().stroke(isSelected ? AppTheme.accent : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.adaptivePlain)
    }
}

#Preview("Round card") {
    ShareCardView(
        content: .round(xp: 84, accuracy: 92, newWords: 6, streakDays: 5, cefr: "A2"),
        qrCode: ShareCardRenderer.qrCode(for: AppLinks.shareURL)
    )
}

#Preview("Duel card") {
    ShareCardView(
        content: .duelResult(
            won: true,
            endReason: "opponent_timeout",
            opponentLabel: "Live opponent",
            language: "tg",
            turnSeconds: 30,
            totalWords: 14,
            longestWord: "донишгоҳ",
            myWordsCount: 7
        ).withTheme(.pamirMidnight),
        qrCode: ShareCardRenderer.qrCode(for: AppLinks.shareURL)
    )
}
