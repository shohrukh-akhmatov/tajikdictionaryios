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
        // Topic, unit and level checks are free, including their writing items.
        // Standalone premium writing practice keeps its existing entitlement.
        guard scope != "topic_test", scope != "unit_test", scope != "level_test" else { return false }
        return self < .plus && hasWriting
    }
}

enum StudyAllowance: String {
    case sentences, translations, writingFeedback

    func limit(for plan: StudyPlan) -> Int? {
        switch self {
        case .sentences: plan < .plus ? 3 : nil
        case .translations: plan < .plus ? 20 : nil
        case .writingFeedback: plan < .plus ? 10 : nil
        }
    }
}
