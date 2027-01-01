import CoreBluetooth
import Foundation

enum GattServiceRemovalCleanup {
    static func clearSubscriptionsForRemovedService<T>(
        serviceId: CBUUID,
        subscriptions: inout GattCharacteristicSubscriptions<T>
    ) {
        _ = subscriptions.removeSubscriptions(matchingServiceId: serviceId)
    }
}