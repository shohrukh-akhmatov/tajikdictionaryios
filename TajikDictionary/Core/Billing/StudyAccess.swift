import Foundation

enum StudyPlan: Int, Comparable {
    case free, adFree, plus, pro

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .free: "Jahon"
        case .adFree: "Remove Ads"
        case .plus: "Jahon Plus"
        case .pro: "Jahon Pro"
        }
    }

    var profileLimit: Int { self == .pro ? LearnerProfile.maxProfiles : 1 }

    func requiresUpgrade(scope: String, hasWriting: Bool) -> Bool {
        self < .plus && (hasWriting || scope == "unit_test" || scope == "level_test")
    }
}

enum StudyAllowance: String {
    case sentences, translations

    func limit(for plan: StudyPlan) -> Int? {
        switch self {
        case .sentences: plan < .plus ? 3 : nil
        case .translations: plan < .plus ? 20 : nil
        }
    }
}
