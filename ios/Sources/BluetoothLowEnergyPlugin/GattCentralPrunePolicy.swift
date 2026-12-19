import Foundation

enum GattCentralPrunePolicy {
    static func deviceIdsToDisconnect(
        formerlySubscribedOnRemovedService: Set<String>,
        hasRemainingSubscription: (String) -> Bool
    ) -> [String] {
        formerlySubscribedOnRemovedService.filter { !hasRemainingSubscription($0) }
    }
}