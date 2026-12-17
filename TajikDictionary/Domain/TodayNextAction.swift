import Foundation

/// Pure selector. This result does not authorize a launch or write progress.
enum TodayNextAction {
    enum Source: Equatable { case saved, reviewedStarter }

    enum Action: String, Equatable {
        case delayedRecall = "DELAYED_RECALL"
        case recall = "RECALL"
        case authenticTask = "AUTHENTIC_TASK"
        case reviewedStarter = "REVIEWED_STARTER"
        case none = "NONE"
    }

    struct Snapshot {
        let targetID: String
        let source: Source
        let approved: Bool
        var delayedDueMs: Int64? = nil
        var recallDueMs: Int64? = nil
        var authenticReady = false
    }

    struct Selection: Equatable {
        let targetID: String?
        let action: Action
        let rationaleTg: String
    }

    static func select(_ snapshot: Snapshot?, nowMs: Int64) -> Selection {
        guard let target = snapshot, nowMs > 0, target.approved,
              !target.targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Selection(targetID: nil, action: .none,
                             rationaleTg: "Ҳоло маводи тасдиқшуда барои оғоз нест.")
        }

        func due(_ deadline: Int64?) -> Bool {
            guard let deadline else { return false }
            return deadline > 0 && deadline <= nowMs
        }

        if target.source == .saved && due(target.delayedDueMs) {
            return Selection(targetID: target.targetID, action: .delayedRecall,
                             rationaleTg: "Вақти санҷиши дертар расид.")
        }
        if target.source == .saved && due(target.recallDueMs) {
            return Selection(targetID: target.targetID, action: .recall,
                             rationaleTg: "Вақти ба ёд овардани калима расид.")
        }
        if target.authenticReady {
            return Selection(targetID: target.targetID, action: .authenticTask,
                             rationaleTg: "Калимаро дар матн истифода баред.")
        }
        if target.source == .reviewedStarter {
            return Selection(targetID: target.targetID, action: .reviewedStarter,
                             rationaleTg: "Маводи санҷидашуда барои оғоз омода аст.")
        }
        return Selection(targetID: nil, action: .none,
                         rationaleTg: "Ҳоло барои ин калима машқи омода нест.")
    }
}
