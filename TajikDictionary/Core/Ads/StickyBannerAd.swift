import Combine
@preconcurrency import GoogleMobileAds
import SwiftUI
import UIKit
@preconcurrency import YandexMobileAds

/// Root-owned route scope. A missing environment, inactive tab or competing
/// modal always denies. A leaf page adds its own exact live admission.
struct InlineAdScope {
    let placements: Set<BannerPlacement>
    let readySnapshot: Bool
    let current: @MainActor () -> Bool

    init(
        placements: Set<BannerPlacement>,
        readySnapshot: Bool = true,
        current: @escaping @MainActor () -> Bool
    ) {
        self.placements = placements
        self.readySnapshot = readySnapshot
        self.current = current
    }

    @MainActor func allows(_ placement: BannerPlacement) -> Bool {
        placements.contains(placement) && current()
    }

    @MainActor func restricting(_ local: @escaping @MainActor () -> Bool) -> InlineAdScope {
        InlineAdScope(placements: placements, readySnapshot: readySnapshot, current: { current() && local() })
    }
}

private struct InlineAdScopeKey: EnvironmentKey {
    static var defaultValue: InlineAdScope? { nil }
}

extension EnvironmentValues {
    var inlineAdScope: InlineAdScope? {
        get { self[InlineAdScopeKey.self] }
        set { self[InlineAdScopeKey.self] = newValue }
    }
}

/// A single in-flow adaptive slot. No global tab banners; no keyboard-hidden
/// UIView remains mounted. A current page predicate is checked again at SDK
/// dispatch and at callbacks so stale outcomes cannot start another leg.
struct InlineBannerAd: View {
    let placement: BannerPlacement
    let admitted: @MainActor () -> Bool
    @Environment(SettingsStore.self) private var settings: SettingsStore?
    @Environment(\.inlineAdScope) private var scope
    @Environment(\.scenePhase) private var scenePhase
    private let ads = AdsManager.shared
    @State private var keyboardVisible = false
    @State private var visit: UUID?
    @State private var startupWidth: CGFloat = 0
    @State private var reachedViewport = false
    @State private var lastStartupKey: InlineBannerStartupKey?

    @MainActor
    private var eligibleBrowse: Bool {
        guard AdConfig.canLoadBanners, visit != nil, reachedViewport, !keyboardVisible, scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              scope?.allows(placement) == true, admitted(),
              let settings, !settings.activeProfile.isChild, !settings.adsRemovedEffective,
              !settings.plusActive, !ads.isAdsSuppressed,
              AdsAvailability.shared.isOnline, AdConfig.slot(for: placement).configured else { return false }
        return true
    }

    @MainActor
    private var current: Bool { eligibleBrowse && ads.canShowAds }

    @MainActor
    private var canStartFromLeaf: Bool {
        // Never interrupt an active lesson with its first consent form. The
        // exact mounted anchor must also have room for the actual inline format.
        placement != .grammarLessonEnd && startupWidth.isFinite && startupWidth >= 300 && eligibleBrowse
    }

    @MainActor
    private var startupKey: InlineBannerStartupKey? {
        guard canStartFromLeaf, !ads.canShowAds, let visit else { return nil }
        return .init(visit: visit, authorityGeneration: ads.authorityGeneration,
                     drainGeneration: ads.consentDrainGeneration)
    }

    var body: some View {
        // Read observable ad/network/scope signals unconditionally before any
        // short-circuiting boolean so SwiftUI never drops its subscription.
        let _ = ads.canShowAds
        let _ = ads.isAdsSuppressed
        let _ = ads.authorityGeneration
        let consentGeneration = ads.bannerConsentGeneration
        let _ = ads.consentDrainGeneration
        let _ = AdsAvailability.shared.isOnline
        let _ = scope?.readySnapshot
        ZStack(alignment: .top) {
            // Keep a zero-height lifecycle anchor while the slot is ineligible;
            // no native ad view exists until the live allowlist grants it.
            Color.clear.frame(height: 0).accessibilityHidden(true)
            if current, let authority = ads.captureAdLoadTicket() {
                let slot = AdConfig.slot(for: placement)
                if slot.configured {
                    WaterfallBannerSlot(slot: slot, authority: authority, admitted: {
                        current && ads.bannerConsentGeneration == consentGeneration
                    })
                        .id(ObjectIdentifier(authority))
                        .id(placement)
                        .id(consentGeneration)
                }
            }
        }
        .onAppear { if visit == nil { visit = UUID(); lastStartupKey = nil } }
        .onDisappear { visit = nil; lastStartupKey = nil; startupWidth = 0; reachedViewport = false }
        .onGeometryChange(for: InlineBannerGeometry.self) { proxy in
            let scrollBounds = proxy.bounds(of: .scrollView)
            let minY = proxy.frame(in: .scrollView).minY
            return InlineBannerGeometry(
                width: proxy.size.width,
                nearViewport: BannerViewportProximity.isNearViewport(
                    minY: minY,
                    viewportHeight: scrollBounds?.height
                )
            )
        } action: { geometry in
            startupWidth = geometry.width
            if geometry.nearViewport { reachedViewport = true }
        }
        .onChange(of: canStartFromLeaf) { _, eligible in
            if !eligible { lastStartupKey = nil }
        }
        .task(id: startupKey) { [key = startupKey] in
            guard let key, startupKey == key, lastStartupKey != key,
                  let authority = ads.captureAdStartupTicket() else { return }
            // A mounted eligible browse slot can start consent/SDK startup even
            // when the Dictionary Explore page was never visited. The live leaf
            // proof must remain current at each actual asynchronous dispatch.
            lastStartupKey = key
            await ads.start(authority: authority, leaf: {
                visit == key.visit && ads.authorityGeneration == key.authorityGeneration && canStartFromLeaf
            })
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
    }
}

struct BannerViewportProximity {
    static let preloadMargin: CGFloat = 160

    static func isNearViewport(minY: CGFloat, viewportHeight: CGFloat?) -> Bool {
        guard let viewportHeight, viewportHeight.isFinite, viewportHeight > 0 else { return true }
        guard minY.isFinite else { return false }
        return minY <= viewportHeight + preloadMargin
    }
}

private struct InlineBannerGeometry: Equatable {
    let width: CGFloat
    let nearViewport: Bool
}

private struct InlineBannerStartupKey: Hashable {
    let visit: UUID
    let authorityGeneration: UUID
    let drainGeneration: Int
}

/// One adaptive size per mounted slot. Geometry jitter, rotation and a return
/// to the old width cannot generate another provider request during that mount.
struct BannerMountWidth: Equatable {
    static let minimumWidth = 300

    enum Change: Equatable { case unchanged, admitted, retired }

    private(set) var pinnedWidth: Int?
    private(set) var retired = false

    var currentWidth: Int { retired ? 0 : (pinnedWidth ?? 0) }

    mutating func observe(_ width: Int) -> Change {
        guard !retired else { return .unchanged }
        if let pinnedWidth {
            guard pinnedWidth != width else { return .unchanged }
            retired = true
            return .retired
        }
        guard width >= Self.minimumWidth else { return .unchanged }
        pinnedWidth = width
        return .admitted
    }

    static func measured(_ width: CGFloat) -> Int {
        guard width.isFinite, width >= 0, width < CGFloat(Int.max) else { return 0 }
        return Int(width.rounded(.down))
    }
}

private struct WaterfallBannerSlot: View {
    let slot: AdConfig.Slot
    let authority: AdsManager.AdultAuthority
    let admitted: @MainActor () -> Bool

    @State private var mountWidth = BannerMountWidth()
    private var width: Int { mountWidth.currentWidth }
    @State private var waterfall: BannerWaterfallState
    @State private var loadedHeight: CGFloat = 0
    @State private var resetGeneration = UUID()
    // Plain MainActor receipt avoids mutating published SwiftUI state while
    // UIViewRepresentable synchronously constructs and dispatches its view.
    @State private var dispatchReceipt = BannerDispatchReceipt()

    private var currentLeg: BannerRenderLeg {
        BannerRenderLeg(provider: waterfall.provider, attemptId: waterfall.attemptId,
            width: width, resetGeneration: resetGeneration)
    }

    init(slot: AdConfig.Slot, authority: AdsManager.AdultAuthority, admitted: @escaping @MainActor () -> Bool) {
        self.slot = slot
        self.authority = authority
        self.admitted = admitted
        _waterfall = State(
            initialValue: Self.initial(slot: slot, authority: authority)
        )
    }

    private static func initial(slot: AdConfig.Slot, authority: AdsManager.AdultAuthority) -> BannerWaterfallState {
        let availability = AdsAvailability.shared
        let manager = AdsManager.shared
        return .initial(
            tryYandex: availability.shouldTryAds && availability.shouldTryYandex &&
                manager.mayRequestBanner(.yandex, authority: authority),
            hasYandexUnit: !slot.yandex.isEmpty,
            hasGoogleUnit: !slot.admob.isEmpty,
            tryGoogle: availability.shouldTryAds && availability.shouldTryGoogle &&
                manager.mayRequestBanner(.google, authority: authority),
            preferred: availability.preferredProvider
        )
    }

    private static let minWidth = BannerMountWidth.minimumWidth

    var body: some View {
        // Capture the native generation for callbacks and timeouts. Width
        // A -> B -> A may reuse the reducer attempt number but never this key.
        let renderedLeg = currentLeg
        VStack(spacing: 0) {
            if waterfall.loaded {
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
                if width >= Self.minWidth, waterfall.provider != .exhausted, admitted() {
                    BannerHost(
                        authority: authority,
                        admitted: { renderedLeg == currentLeg && admitted() },
                        provider: waterfall.provider,
                        slot: slot,
                        width: CGFloat(width),
                        attemptId: renderedLeg.attemptId,
                        didDispatch: { dispatchReceipt.mark(renderedLeg) },
                        onEvent: { event, height in
                            handle(event, height: height, renderedLeg: renderedLeg)
                        }
                    )
                    // A fresh native instance for every exact generation.
                    .id(renderedLeg)
                    .frame(
                        width: CGFloat(width),
                        height: waterfall.loaded ? loadedHeight : 250,
                        alignment: .top
                    )
                    .opacity(waterfall.loaded ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: waterfall.loaded ? loadedHeight : 0, alignment: .top)
            .clipped()
            .allowsHitTesting(waterfall.loaded)
        }
        .padding(.vertical, waterfall.loaded ? 12 : 0)
        .background(AppTheme.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppLanguage.localized( "Advertisement"))
        .onGeometryChange(for: Int.self) { proxy in
            BannerMountWidth.measured(proxy.size.width)
        } action: { newWidth in
            // Match Android: one eligible width per mount. Resizing retires the
            // native leg (even if loaded or in flight), rather than repeatedly
            // dispatching fresh requests while a window is being resized.
            let change = mountWidth.observe(newWidth)
            guard change != .unchanged else { return }
            resetGeneration = UUID()
            dispatchReceipt.clear()
            loadedHeight = 0
            if change == .admitted {
                waterfall = Self.initial(slot: slot, authority: authority)
            } else {
                waterfall = .init(provider: .exhausted)
            }
        }
        .task(id: BannerTimeoutKey(leg: renderedLeg, loaded: waterfall.loaded)) {
            guard renderedLeg == currentLeg, admitted(), !waterfall.loaded,
                  renderedLeg.width >= Self.minWidth, renderedLeg.provider != .exhausted else { return }
            let attemptId = renderedLeg.attemptId
            let timeout = renderedLeg.provider == .yandex ? BannerWaterfall.yandexTimeout : BannerWaterfall.googleTimeout
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return // the leg ended (loaded, failed, or the view went away)
            }
            guard renderedLeg == currentLeg, admitted(), !waterfall.loaded,
                  dispatchReceipt.matches(renderedLeg) else { return }
            switch renderedLeg.provider {
            case .yandex:
                AdsManager.log("Yandex banner timed out")
                handle(.yandexTimedOut(attemptId: attemptId), height: nil, renderedLeg: renderedLeg)
            case .google:
                AdsManager.log("AdMob banner timed out")
                handle(.googleTimedOut(attemptId: attemptId), height: nil, renderedLeg: renderedLeg)
            case .exhausted:
                break
            }
        }
    }

    private func handle(_ event: BannerWaterfallEvent, height: CGFloat?, renderedLeg: BannerRenderLeg) {
        guard renderedLeg.accepts(event, current: currentLeg), admitted(),
              AdsManager.shared.mayDispatchAdLoad(authority) else { return }
        let previous = waterfall
        guard previous.provider == event.provider else { return }
        let availability = AdsAvailability.shared
        let manager = AdsManager.shared
        // A skipped leg (consent/cooldown race before dispatch) is not a
        // network failure. Any real SDK callback needs current provider consent.
        if event.isLoad || event.isFailure {
            guard dispatchReceipt.matches(renderedLeg),
                  manager.mayRequestBanner(event.provider, authority: authority) else { return }
        }
        let fallbackEligible = previous.fallback.map {
            availability.shouldTryAds && availability.canTry($0) &&
                manager.mayRequestBanner($0, authority: authority)
        } ?? false
        let next = BannerWaterfall.reduce(previous, event, fallbackEligible: fallbackEligible)
        // Height belongs to the exact accepted loaded event, never a later
        // provider/generation. A valid refresh of the same leg can resize.
        switch event {
        case .yandexLoaded where renderedLeg.provider == .yandex,
             .googleLoaded where renderedLeg.provider == .google:
            guard next.loaded, let height, BannerMeasuredHeight.isValid(height) else {
                AdsManager.log("Banner loaded with invalid height")
                return
            }
            loadedHeight = height
            AdsManager.log(renderedLeg.provider == .yandex ? "Yandex banner loaded" : "AdMob banner loaded")
        default:
            break
        }
        // A valid SDK refresh is another actual fill, even when the reducer
        // is already loaded. Its provider becomes the next slot's preference.
        if event.isLoad { availability.recordSuccess(event.provider) }
        guard next != previous else { return }
        let isOnline = availability.isOnline
        if event.isFailure { availability.recordFailure(event.provider, isOnline: isOnline) }
        if next.exhaustedAfterAllConfiguredFailures(hasYandexUnit: !slot.yandex.isEmpty,
                                                     hasGoogleUnit: !slot.admob.isEmpty) {
            availability.recordAdsFailure(isOnline: isOnline)
        }
        waterfall = next
    }
}

// Never mistake the provisional UIKit layout height for a loaded ad
// or silently crop an oversize creative to the configured maximum.
enum BannerMeasuredHeight {
    static func isValid(_ height: CGFloat) -> Bool {
        height.isFinite && height > 0 && height <= 250
    }

    static func firstValid(_ heights: [CGFloat]) -> CGFloat? {
        heights.first(where: isValid)
    }
}

struct BannerRenderLeg: Hashable {
    let provider: BannerProvider
    let attemptId: Int
    let width: Int
    let resetGeneration: UUID

    func accepts(_ event: BannerWaterfallEvent, current: Self) -> Bool {
        self == current && event.attemptId == attemptId
    }
}

@MainActor
final class BannerDispatchReceipt {
    private var dispatched: BannerRenderLeg?
    func mark(_ leg: BannerRenderLeg) { dispatched = leg }
    func matches(_ leg: BannerRenderLeg) -> Bool { dispatched == leg }
    func clear() { dispatched = nil }
}

private struct BannerTimeoutKey: Hashable {
    let leg: BannerRenderLeg
    let loaded: Bool
}

/// Hosts exactly one network's banner view for one waterfall leg.
private struct BannerHost: UIViewRepresentable {
    let authority: AdsManager.AdultAuthority
    let admitted: @MainActor () -> Bool
    let provider: BannerProvider
    let slot: AdConfig.Slot
    let width: CGFloat
    let attemptId: Int
    let didDispatch: @MainActor () -> Void
    let onEvent: @MainActor (BannerWaterfallEvent, CGFloat?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(authority: authority, admitted: admitted, attemptId: attemptId, onEvent: onEvent)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.clipsToBounds = true
        let coordinator = context.coordinator
        guard admitted(), AdsManager.shared.mayDispatchAdLoad(authority) else {
            coordinator.isActive = false
            return container
        }
        let availability = AdsAvailability.shared
        // Another slot may have opened the provider breaker, or consent may
        // have changed after this leg was selected. Skip without recording
        // any failure, and permit only its original one-shot alternative.
        guard availability.shouldTryAds, availability.canTry(provider),
              AdsManager.shared.mayRequestBanner(provider, authority: authority) else {
            Task { @MainActor in
                guard coordinator.isActive else { return }
                switch provider {
                case .yandex: coordinator.skip(.yandexSkipped(attemptId: attemptId))
                case .google: coordinator.skip(.googleSkipped(attemptId: attemptId))
                case .exhausted: break
                }
            }
            return container
        }
        switch provider {
        case .yandex:
            let view = BannerAdView(adSize: BannerAdSize.inline(width: width, maxHeight: 250))
            coordinator.yandexView = view
            view.delegate = coordinator
            install(view, in: container)
            didDispatch()
            AdsManager.log("Requesting Yandex banner")
            view.loadAd(with: AdRequest(adUnitID: slot.yandex))
        case .google:
            guard AdsManager.shared.prepareGoogleBannerRequest(authority), admitted() else {
                coordinator.isActive = false
                return container
            }
            let view = BannerView(adSize: inlineAdaptiveBanner(width: width, maxHeight: 250))
            coordinator.googleView = view
            view.adUnitID = slot.admob
            view.rootViewController = UIApplication.topViewController()
            view.delegate = coordinator
            view.adSizeDelegate = coordinator
            install(view, in: container)
            didDispatch()
            AdsManager.log("Requesting AdMob banner")
            view.load(Request())
        case .exhausted:
            break
        }
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.admitted = admitted
        guard admitted(), AdsManager.shared.mayDispatchAdLoad(authority) else {
            context.coordinator.retire()
            container.subviews.forEach { $0.removeFromSuperview() }
            return
        }
        context.coordinator.onEvent = onEvent
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.retire()
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    private func install(_ view: UIView, in container: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor),
        ])
    }

    @MainActor
    final class Coordinator: NSObject, BannerAdViewDelegate, BannerViewDelegate, AdSizeDelegate {
        var admitted: @MainActor () -> Bool
        var onEvent: @MainActor (BannerWaterfallEvent, CGFloat?) -> Void
        weak var yandexView: BannerAdView?
        weak var googleView: BannerView?
        var isActive = true
        private var lastGoogleAdSizeHeight: CGFloat?
        private var receivedGoogleAd = false

        func retire() {
            isActive = false
            receivedGoogleAd = false
            lastGoogleAdSizeHeight = nil
            yandexView?.delegate = nil
            googleView?.delegate = nil
            googleView?.adSizeDelegate = nil
        }
        private let attemptId: Int
        private let authority: AdsManager.AdultAuthority

        init(
            authority: AdsManager.AdultAuthority,
            admitted: @escaping @MainActor () -> Bool,
            attemptId: Int,
            onEvent: @escaping @MainActor (BannerWaterfallEvent, CGFloat?) -> Void
        ) {
            self.authority = authority
            self.admitted = admitted
            self.attemptId = attemptId
            self.onEvent = onEvent
        }

        func skip(_ event: BannerWaterfallEvent) { send(event) }

        private func send(_ event: BannerWaterfallEvent, height: CGFloat? = nil) {
            guard isActive, admitted(), AdsManager.shared.mayDispatchAdLoad(authority) else { return }
            // The reducer holder atomically admits the exact generation,
            // event and height; callbacks cannot publish height on their own.
            onEvent(event, height)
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
                guard let self, self.isActive, let view = self.yandexView,
                      view === adView else { return }
                view.invalidateIntrinsicContentSize()
                view.superview?.setNeedsLayout()
                let measured = BannerMeasuredHeight.firstValid([
                    view.adContentSize().height,
                    view.intrinsicContentSize.height,
                ])
                self.send(.yandexLoaded(attemptId: self.attemptId), height: measured)
            }
        }

        nonisolated func bannerAdViewDidFailLoading(_ adView: BannerAdView, error: Error) {
            let nsError = error as NSError
            let domain = nsError.domain
            let code = nsError.code
            runOnMain { [weak self] in
                guard let self, self.isActive, self.yandexView === adView,
                      self.admitted(), AdsManager.shared.mayDispatchAdLoad(self.authority) else { return }
                AdsManager.logBannerFailure(.yandex, domain: domain, code: code)
                self.send(.yandexFailed(attemptId: self.attemptId))
            }
        }

        nonisolated func bannerAdViewDidClick(_ adView: BannerAdView) {}

        nonisolated func bannerAdView(
            _ adView: BannerAdView,
            didTrackImpression impressionData: (any YandexMobileAds.ImpressionData)?
        ) {}

        // AdMob
        func adView(_ bannerView: BannerView, willChangeAdSizeTo size: AdSize) {
            guard isActive, googleView === bannerView,
                  admitted(), AdsManager.shared.mayDispatchAdLoad(authority) else { return }
            let height = cgSize(for: size).height
            lastGoogleAdSizeHeight = BannerMeasuredHeight.isValid(height) ? height : nil
            // Size can arrive after didReceiveAd. The size event alone is
            // never treated as a successful fill.
            if receivedGoogleAd, let height = lastGoogleAdSizeHeight {
                send(.googleLoaded(attemptId: attemptId), height: height)
            }
        }

        nonisolated func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            runOnMain { [weak self] in
                guard let self, self.isActive, self.googleView === bannerView,
                      self.admitted(), AdsManager.shared.mayDispatchAdLoad(self.authority) else { return }
                self.receivedGoogleAd = true
                bannerView.invalidateIntrinsicContentSize()
                bannerView.superview?.setNeedsLayout()
                let measured = BannerMeasuredHeight.firstValid([
                    self.lastGoogleAdSizeHeight ?? 0,
                    bannerView.intrinsicContentSize.height,
                    cgSize(for: bannerView.adSize).height,
                ])
                self.send(.googleLoaded(attemptId: self.attemptId), height: measured)
            }
        }

        nonisolated func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            let nsError = error as NSError
            let domain = nsError.domain
            let code = nsError.code
            runOnMain { [weak self] in
                guard let self, self.isActive, self.googleView === bannerView,
                      self.admitted(), AdsManager.shared.mayDispatchAdLoad(self.authority) else { return }
                self.receivedGoogleAd = false
                self.lastGoogleAdSizeHeight = nil
                AdsManager.logBannerFailure(.google, domain: domain, code: code)
                self.send(.googleFailed(attemptId: self.attemptId))
            }
        }
    }
}
