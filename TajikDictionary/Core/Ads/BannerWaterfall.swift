import Foundation

/// One ordered pair at most per rendered slot generation; a callback for an
/// older provider, attempt, or native generation cannot affect a newer one.
enum BannerProvider: Sendable, Hashable {
    case yandex, google, exhausted
}

struct BannerWaterfallState: Sendable, Equatable {
    var provider: BannerProvider = .yandex
    var attemptId = 0
    var loaded = false
    var fallback: BannerProvider? = nil
    var failedProviders: Set<BannerProvider> = []

    static func initial(
        tryYandex: Bool,
        hasYandexUnit: Bool = true,
        hasGoogleUnit: Bool = true,
        tryGoogle: Bool = true,
        preferred: BannerProvider = .yandex
    ) -> BannerWaterfallState {
        let yandex = hasYandexUnit && tryYandex
        let google = hasGoogleUnit && tryGoogle
        if google && (preferred == .google || !yandex) {
            return .init(provider: .google, fallback: hasYandexUnit ? .yandex : nil)
        }
        if yandex {
            return .init(provider: .yandex, fallback: hasGoogleUnit ? .google : nil)
        }
        return .init(provider: .exhausted)
    }

    func exhaustedAfterAllConfiguredFailures(hasYandexUnit: Bool, hasGoogleUnit: Bool) -> Bool {
        let configured = Set([hasYandexUnit ? BannerProvider.yandex : nil,
                              hasGoogleUnit ? BannerProvider.google : nil].compactMap { $0 })
        return provider == .exhausted && !configured.isEmpty && failedProviders == configured
    }
}

enum BannerWaterfallEvent: Sendable, Equatable {
    case yandexLoaded(attemptId: Int)
    case yandexFailed(attemptId: Int)
    case yandexTimedOut(attemptId: Int)
    case yandexSkipped(attemptId: Int)
    case googleLoaded(attemptId: Int)
    case googleFailed(attemptId: Int)
    case googleTimedOut(attemptId: Int)
    case googleSkipped(attemptId: Int)

    var attemptId: Int {
        switch self {
        case .yandexLoaded(let id), .yandexFailed(let id), .yandexTimedOut(let id), .yandexSkipped(let id),
             .googleLoaded(let id), .googleFailed(let id), .googleTimedOut(let id), .googleSkipped(let id): id
        }
    }

    var provider: BannerProvider {
        switch self {
        case .yandexLoaded, .yandexFailed, .yandexTimedOut, .yandexSkipped: .yandex
        case .googleLoaded, .googleFailed, .googleTimedOut, .googleSkipped: .google
        }
    }

    var isLoad: Bool {
        switch self {
        case .yandexLoaded, .googleLoaded: true
        default: false
        }
    }

    var isFailure: Bool {
        switch self {
        case .yandexFailed, .yandexTimedOut, .googleFailed, .googleTimedOut: true
        default: false
        }
    }
}

enum BannerWaterfall {
    static let yandexTimeout: Duration = .seconds(8)
    static let googleTimeout: Duration = .seconds(15)

    static func reduce(
        _ state: BannerWaterfallState,
        _ event: BannerWaterfallEvent,
        fallbackEligible: Bool
    ) -> BannerWaterfallState {
        guard event.attemptId == state.attemptId, event.provider == state.provider,
              state.provider != .exhausted else { return state }
        var next = state
        if event.isLoad {
            next.loaded = true
            return next
        }
        guard !state.loaded else { return state }
        if event.isFailure { next.failedProviders.insert(state.provider) }
        next.provider = fallbackEligible ? (state.fallback ?? .exhausted) : .exhausted
        next.fallback = nil
        next.attemptId += 1
        return next
    }
}
