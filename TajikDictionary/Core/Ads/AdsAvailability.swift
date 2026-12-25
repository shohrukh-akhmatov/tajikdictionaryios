import Foundation
import Network
import Observation

/// Process-wide symmetric, monotonic provider breakers. Latest actual fill wins
/// preference, but only a healthy provider may be selected. No persistence,
/// periodic retries or wall-clock dependence.
@MainActor
@Observable
final class AdsAvailability {
    static let shared = AdsAvailability()

    nonisolated static let yandexBackoffRetry: TimeInterval = 10
    nonisolated static let yandexBackoffFirst: TimeInterval = 5 * 60
    nonisolated static let yandexBackoffMax: TimeInterval = 15 * 60
    nonisolated static let adsFailureThreshold = 3
    nonisolated static let adsCooldown: TimeInterval = 6 * 60 * 60

    private struct Breaker {
        var failures = 0
        var until: TimeInterval = 0
    }
    @ObservationIgnored private var yandex = Breaker()
    @ObservationIgnored private var google = Breaker()
    private(set) var preferredProvider: BannerProvider = .yandex
    @ObservationIgnored private var adsFailures = 0
    @ObservationIgnored private var adsCooldownUntil: TimeInterval = 0
    private(set) var isOnline = true
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

    /// Monotonic seconds that keep counting while the device sleeps. Injectable for tests.
    @ObservationIgnored private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = AdsAvailability.monotonicNow, monitorNetwork: Bool = true) {
        self.now = now
        if monitorNetwork {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status != .unsatisfied
                Task { @MainActor [weak self] in
                    self?.isOnline = online
                }
            }
            monitor.start(queue: DispatchQueue(label: "tj.tajikdictionary.ads.network"))
            self.pathMonitor = monitor
        }
    }

    nonisolated static func monotonicNow() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    var shouldTryYandex: Bool { canTry(.yandex) }
    var shouldTryGoogle: Bool { canTry(.google) }
    var shouldTryAds: Bool { now() >= adsCooldownUntil }

    func canTry(_ provider: BannerProvider) -> Bool {
        switch provider {
        case .yandex: now() >= yandex.until
        case .google: now() >= google.until
        case .exhausted: false
        }
    }

    func recordSuccess(_ provider: BannerProvider) {
        switch provider {
        case .yandex: yandex = Breaker()
        case .google: google = Breaker()
        case .exhausted: return
        }
        preferredProvider = provider
        recordAdsSuccess()
    }

    func recordYandexSuccess() { recordSuccess(.yandex) }

    func recordAdsSuccess() {
        adsFailures = 0
        adsCooldownUntil = 0
    }

    func recordFailure(_ provider: BannerProvider, isOnline: Bool = true) {
        guard isOnline else { return }
        let observed = now()
        func failed(_ breaker: Breaker) -> Breaker {
            let failures = min(breaker.failures + 1, 3)
            let backoff: TimeInterval = switch failures {
            case 1: Self.yandexBackoffRetry
            case 2: Self.yandexBackoffFirst
            default: Self.yandexBackoffMax
            }
            return Breaker(failures: failures, until: observed + backoff)
        }
        switch provider {
        case .yandex: yandex = failed(yandex)
        case .google: google = failed(google)
        case .exhausted: break
        }
    }

    func recordYandexFailure(isOnline: Bool = true) {
        recordFailure(.yandex, isOnline: isOnline)
    }

    /// Only called after a real failure from every configured provider for the
    /// exact slot. Skipped/cancelled generations must never trip this breaker.
    func recordAdsFailure(isOnline: Bool = true) {
        guard isOnline, shouldTryAds else { return }
        adsFailures += 1
        if adsFailures >= Self.adsFailureThreshold {
            adsFailures = 0
            adsCooldownUntil = now() + Self.adsCooldown
        }
    }
}
