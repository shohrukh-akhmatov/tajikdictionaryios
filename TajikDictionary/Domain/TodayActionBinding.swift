import Foundation

/// A pure adapter. The caller must read the latest state, authorize and dispatch
/// synchronously on the same UI actor. Neither a cached offer nor this type
/// proves the supplied route or profile activation came from a trusted source.
enum TodayActionBinding {
    struct ProfileScope: Equatable {
        let profileID: String
        let activationGeneration: Int64

        fileprivate var valid: Bool {
            activationGeneration > 0 && !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    struct Route: Equatable {
        let scope: ProfileScope
        let targetID: String
        let action: TodayNextAction.Action
        let routeKey: String
    }

    struct Snapshot {
        let activeScope: ProfileScope
        let contentScope: ProfileScope
        let selectionInputs: TodayNextAction.Snapshot?
        let resolvedRoute: Route?
    }

    struct Offer: Equatable {
        let route: Route
        let rationaleTg: String
    }

    static func render(_ snapshot: Snapshot?, nowMs: Int64) -> Offer? {
        guard let snapshot, snapshot.activeScope.valid,
              snapshot.activeScope == snapshot.contentScope,
              let route = snapshot.resolvedRoute, route.scope == snapshot.activeScope,
              !route.routeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let next = TodayNextAction.select(snapshot.selectionInputs, nowMs: nowMs)
        guard next.action != .none, let targetID = next.targetID,
              targetID == route.targetID, next.action == route.action else { return nil }
        return Offer(route: route, rationaleTg: next.rationaleTg)
    }

    static func authorize(_ displayed: Offer, latest: Snapshot?, nowMs: Int64) -> Route? {
        guard let current = render(latest, nowMs: nowMs), current == displayed else { return nil }
        return current.route
    }
}
