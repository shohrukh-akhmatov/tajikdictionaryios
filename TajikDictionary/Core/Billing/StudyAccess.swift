import Foundation

enum StudyPlan: Int, Comparable {
    case free, plus, pro

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .free: "Jahon"
        case .plus: "Jahon Plus"
        case .pro: "Jahon Pro"
        }
    }

    func requiresUpgrade(scope: String, hasWriting: Bool) -> Bool {
        self == .free && (hasWriting || scope == "unit_test" || scope == "level_test")
    }
}

enum StudyAllowance: String {
    case sentences, translations, deepQuestions

    func limit(for plan: StudyPlan) -> Int? {
        switch self {
        case .sentences: plan == .free ? 3 : nil
        case .translations: plan == .free ? 20 : nil
        case .deepQuestions: plan == .pro ? 5 : 0
        }
    }
}
