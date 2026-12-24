import Combine
@preconcurrency import GoogleMobileAds
import SwiftUI
import UIKit
@preconcurrency import YandexMobileAds

/// A banner pinned to the bottom of the screen with the same Yandex → Google waterfall as the
/// Android app's `PinnedBanner`:
///
/// - One network view at a time; each leg gets 30 s before the waterfall moves on.
/// - Skips straight to Google while the Yandex breaker is open, and shows nothing while the
///   whole-ads breaker is open (`AdsAvailability`).
/// - Takes no height until a creative has loaded, so an offline user never sees an empty strip.
///   When both networks fail it stays collapsed for the rest of this screen visit.
/// - Hidden while the keyboard is up, so it never sits between the text field and the keys.
/// - Switches to the word-detail ad unit while a word detail screen is pushed in this tab.
struct StickyBannerAd: View {
    var isActive: Bool = true
    @Environment(SettingsStore.self) private var settings: SettingsStore?
    private let ads = AdsManager.shared
    @State private var keyboardVisible = false

    var body: some View {
        VStack(spacing: 0) {
            if isActive,
               let authority = ads.captureAdLoadTicket(),
               ads.canShowAds,
               !ads.isAdsSuppressed,
               !(settings?.adsRemovedEffective ?? false),
               !(settings?.activeProfile.isChild ?? false),
               AdsAvailability.shared.isOnline,
               AdsAvailability.shared.shouldTryAds {
                let isEntry = ads.entryScreensVisible > 0
                let slot = isEntry ? AdConfig.entryBanner : AdConfig.banner
                if !slot.yandex.isEmpty || !slot.admob.isEmpty {
                    WaterfallBannerSlot(slot: slot, isHidden: keyboardVisible, authority: authority)
                        .id(ObjectIdentifier(authority))
                        .id(isEntry) // fresh waterfall when the ad unit changes
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
    }
}

private struct WaterfallBannerSlot: View {
    let slot: AdConfig.Slot
    let isHidden: Bool
    let authority: AdsManager.AdultAuthority

    @State private var width = 0
    @State private var waterfall: BannerWaterfallState
    @State private var loadedHeight: CGFloat = 0

    init(slot: AdConfig.Slot, isHidden: Bool, authority: AdsManager.AdultAuthority) {
        self.slot = slot
        self.isHidden = isHidden
        self.authority = authority
        _waterfall = State(
            initialValue: BannerWaterfallState.initial(
                tryYandex: AdsAvailability.shared.shouldTryYandex,
                hasYandexUnit: !slot.yandex.isEmpty,
                hasGoogleUnit: !slot.admob.isEmpty
            )
        )
    }

    private static let minWidth = 32

    var body: some View {
        VStack(spacing: 0) {
            if !isHidden && waterfall.loaded {
                Divider()
                HStack {
                    Text(AppLanguage.localized("Ad"))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                    Spacer()
                }
            }
            ZStack(alignment: .top) {
                if width >= Self.minWidth, waterfall.provider != .exhausted {
                    BannerHost(
                        authority: authority,
                        provider: waterfall.provider,
                        slot: slot,
                        width: CGFloat(width),
                        attemptId: waterfall.attemptId,
                        onEvent: handle,
                        onHeight: { loadedHeight = $0 }
                    )
                    // A new provider view for every leg and every width.
                    .id(LegKey(provider: waterfall.provider, attemptId: waterfall.attemptId, width: width))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: (!isHidden && waterfall.loaded) ? loadedHeight : 0, alignment: .top)
            .clipped()
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
        }
        .background(AppTheme.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppLanguage.localized( "Advertisement"))
        .onGeometryChange(for: Int.self) { proxy in
            Int(proxy.size.width.rounded())
        } action: { newWidth in
            guard newWidth != width else { return }
            width = newWidth
            // Rotation or a resized window: start the waterfall over at the new width.
            waterfall = .initial(
                tryYandex: AdsAvailability.shared.shouldTryYandex,
                hasYandexUnit: !slot.yandex.isEmpty,
                hasGoogleUnit: !slot.admob.isEmpty
            )
            loadedHeight = 0
        }
        .task(id: LegKey(provider: waterfall.provider, attemptId: waterfall.attemptId, width: waterfall.loaded ? -1 : width)) {
            guard !waterfall.loaded, width >= Self.minWidth, waterfall.provider != .exhausted else { return }
            let attemptId = waterfall.attemptId
            let timeout = waterfall.provider == .yandex ? BannerWaterfall.yandexTimeout : BannerWaterfall.googleTimeout
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return // the leg ended (loaded, failed, or the view went away)
            }
            switch waterfall.provider {
            case .yandex:
                AdsManager.log("Yandex banner timed out")
                handle(.yandexTimedOut(attemptId: attemptId))
            case .google:
                AdsManager.log("AdMob banner timed out")
                handle(.googleTimedOut(attemptId: attemptId))
            case .exhausted:
                break
            }
        }
    }

    private func handle(_ event: BannerWaterfallEvent) {
        guard AdsManager.shared.isAdLoadCurrent(authority) else { return }
        let previous = waterfall
        let next = BannerWaterfall.reduce(previous, event, hasGoogleUnit: !slot.admob.isEmpty)
        guard next != previous else { return }
        let availability = AdsAvailability.shared
        let isOnline = availability.isOnline
        switch event {
        case .yandexLoaded: availability.recordYandexSuccess()
        case .googleLoaded: availability.recordAdsSuccess()
        case .yandexFailed, .yandexTimedOut: availability.recordYandexFailure(isOnline: isOnline)
        case .googleFailed, .googleTimedOut: break
        }
        if next.provider == .exhausted { availability.recordAdsFailure(isOnline: isOnline) }
        waterfall = next
    }
}

private struct LegKey: Hashable {
    let provider: BannerProvider
    let attemptId: Int
    let width: Int
}

/// Hosts exactly one network's banner view for one waterfall leg.
private struct BannerHost: UIViewRepresentable {
    let authority: AdsManager.AdultAuthority
    let provider: BannerProvider
    let slot: AdConfig.Slot
    let width: CGFloat
    let attemptId: Int
    let onEvent: @MainActor (BannerWaterfallEvent) -> Void
    let onHeight: @MainActor (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(authority: authority, attemptId: attemptId, onEvent: onEvent, onHeight: onHeight)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.clipsToBounds = true
        let coordinator = context.coordinator
        guard AdsManager.shared.mayDispatchAdLoad(authority) else {
            coordinator.isActive = false
            return container
        }
        switch provider {
        case .yandex:
            let view = BannerAdView(adSize: BannerAdSize.sticky(containerWidth: width))
            coordinator.yandexView = view
            view.delegate = coordinator
            install(view, in: container)
            view.loadAd(with: AdRequest(adUnitID: slot.yandex))
        case .google:
            let view = BannerView(adSize: currentOrientationAnchoredAdaptiveBanner(width: width))
            view.adUnitID = slot.admob
            view.rootViewController = UIApplication.topViewController()
            view.delegate = coordinator
            install(view, in: container)
            view.load(Request())
        case .exhausted:
            break
        }
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard AdsManager.shared.isAdLoadCurrent(authority) else {
            context.coordinator.isActive = false
            container.subviews.forEach { $0.removeFromSuperview() }
            return
        }
        context.coordinator.onEvent = onEvent
        context.coordinator.onHeight = onHeight
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.isActive = false
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    private func install(_ view: UIView, in container: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
        ])
    }

    @MainActor
    final class Coordinator: NSObject, BannerAdViewDelegate, BannerViewDelegate {
        var onEvent: @MainActor (BannerWaterfallEvent) -> Void
        var onHeight: @MainActor (CGFloat) -> Void
        weak var yandexView: BannerAdView?
        var isActive = true
        private let attemptId: Int
        private let authority: AdsManager.AdultAuthority

        init(
            authority: AdsManager.AdultAuthority,
            attemptId: Int,
            onEvent: @escaping @MainActor (BannerWaterfallEvent) -> Void,
            onHeight: @escaping @MainActor (CGFloat) -> Void
        ) {
            self.authority = authority
            self.attemptId = attemptId
            self.onEvent = onEvent
            self.onHeight = onHeight
        }

        private func send(_ event: BannerWaterfallEvent, height: CGFloat? = nil) {
            guard isActive, AdsManager.shared.isAdLoadCurrent(authority) else { return }
            if let height { onHeight(height) }
            onEvent(event)
        }

        private nonisolated func runOnMain(_ work: @escaping @MainActor () -> Void) {
            if Thread.isMainThread {
                MainActor.assumeIsolated(work)
            } else {
                Task { @MainActor in work() }
            }
        }

        // Yandex
        nonisolated func bannerAdViewDidLoad(_ adView: BannerAdView) {
            runOnMain { [weak self] in
                guard let self, self.isActive, let view = self.yandexView else { return }
                self.send(.yandexLoaded(attemptId: self.attemptId), height: view.adContentSize().height)
            }
        }

        nonisolated func bannerAdViewDidFailLoading(_ adView: BannerAdView, error: Error) {
            let message = error.localizedDescription
            runOnMain { [weak self] in
                guard let self else { return }
                AdsManager.log("Yandex banner failed: \(message)")
                self.send(.yandexFailed(attemptId: self.attemptId))
            }
        }

        nonisolated func bannerAdViewDidClick(_ adView: BannerAdView) {}

        nonisolated func bannerAdView(
            _ adView: BannerAdView,
            didTrackImpression impressionData: (any YandexMobileAds.ImpressionData)?
        ) {}

        // AdMob
        nonisolated func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            runOnMain { [weak self] in
                guard let self else { return }
                self.send(.googleLoaded(attemptId: self.attemptId), height: bannerView.adSize.size.height)
            }
        }

        nonisolated func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            let message = error.localizedDescription
            runOnMain { [weak self] in
                guard let self else { return }
                AdsManager.log("AdMob banner failed: \(message)")
                self.send(.googleFailed(attemptId: self.attemptId))
            }
        }
    }
}

extension View {
    /// Pins the waterfall banner below the screen content in its own layout slot (above the tab bar
    /// in a tab), reserving exact height so it never overlaps scrollable lower content.
    func stickyBannerAd(isActive: Bool = true) -> some View {
        VStack(spacing: 0) {
            self
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            StickyBannerAd(isActive: isActive)
        }
    }
}
