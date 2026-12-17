import Foundation
import SwiftUI

/// View-session choices only; never writes learner progress or persisted preferences.
struct TodayActionChoices {
    struct Identity: Hashable {
        private let profile, target, route: Data
        private let activationGeneration: Int64
        private let action: String
        #if DEBUG
        private let privateActivation: UUID?
        #endif

        init(_ bound: TodayActionBinding.Route) {
            profile = Data(bound.scope.profileID.utf8)
            activationGeneration = bound.scope.activationGeneration
            target = Data(bound.targetID.utf8)
            route = Data(bound.routeKey.utf8)
            action = bound.action.rawValue
            #if DEBUG
            privateActivation = nil
            #endif
        }

        #if DEBUG
        init(privateProfile: String, activation: UUID, candidateRevision: Data) {
            profile = Data(privateProfile.utf8)
            privateActivation = activation
            activationGeneration = 0
            target = candidateRevision
            route = Data()
            action = ""
        }
        #endif
    }

    enum Visibility: Equatable { case start, later, skipped }

    private var identity: Identity?
    private var choice: Visibility = .start

    func visibility(for offer: Identity?) -> Visibility? {
        guard let offer else { return nil }
        return offer == identity ? choice : .start
    }

    mutating func observe(_ offer: Identity?) {
        guard let offer, offer != identity else { return }
        identity = offer
        choice = .start
    }

    func canStart(_ offer: Identity) -> Bool {
        identity == offer && choice == .start
    }

    mutating func deferOffer(_ offer: Identity) {
        guard canStart(offer) else { return }
        choice = .later
    }

    mutating func skip(_ offer: Identity) {
        guard canStart(offer) else { return }
        choice = .skipped
    }

    mutating func showAgain(_ offer: Identity) {
        guard identity == offer, choice == .later else { return }
        choice = .start
    }
}

enum TodayActionLabel {
    case start, later, skip, showAgain

    func text(_ language: AppLanguage) -> String {
        let copy: (tg: String, ru: String, en: String, uz: String)
        switch self {
        case .start: copy = ("Оғоз кардан", "Начать", "Start", "Boshlash")
        case .later: copy = ("Баъдтар", "Позже", "Later", "Keyinroq")
        case .skip: copy = ("Гузарондан", "Пропустить", "Skip", "Oʻtkazib yuborish")
        case .showAgain: copy = ("Боз нишон додан", "Показать снова", "Show again", "Yana ko‘rsatish")
        }
        switch language {
        case .tajik: return copy.tg
        case .russian: return copy.ru
        case .english: return copy.en
        case .uzbek: return copy.uz
        }
    }
}
