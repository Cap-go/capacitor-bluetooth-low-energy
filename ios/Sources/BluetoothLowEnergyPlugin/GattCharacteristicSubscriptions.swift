import CoreBluetooth
import Foundation

struct GattCharacteristicSubscriptions<T> {
    private var subscribersByCharacteristicKey: [String: [String: T]] = [:]

    mutating func subscribe(characteristicKey: String, deviceId: String, central: T) {
        var map = subscribersByCharacteristicKey[characteristicKey] ?? [:]
        map[deviceId] = central
        subscribersByCharacteristicKey[characteristicKey] = map
    }

    mutating func unsubscribe(characteristicKey: String, deviceId: String) {
        guard var map = subscribersByCharacteristicKey[characteristicKey] else {
            return
        }
        map.removeValue(forKey: deviceId)
        if map.isEmpty {
            subscribersByCharacteristicKey.removeValue(forKey: characteristicKey)
        } else {
            subscribersByCharacteristicKey[characteristicKey] = map
        }
    }

    func hasSubscription(deviceId: String) -> Bool {
        for map in subscribersByCharacteristicKey.values where map[deviceId] != nil {
            return true
        }
        return false
    }

    func subscribers(forCharacteristicKey characteristicKey: String) -> [String: T] {
        subscribersByCharacteristicKey[characteristicKey] ?? [:]
    }

    mutating func removeAll() {
        subscribersByCharacteristicKey.removeAll()
    }

    mutating func removeSubscriptions(forServiceUUID serviceUUID: String) {
        removeSubscriptions(matchingServiceId: CBUUID(string: serviceUUID))
    }

    @discardableResult
    mutating func removeSubscriptions(matchingServiceId serviceId: CBUUID) -> Set<String> {
        var removedDeviceIds = Set<String>()
        var kept: [String: [String: T]] = [:]
        for (key, map) in subscribersByCharacteristicKey {
            let servicePart = key.split(separator: "/", maxSplits: 1).first.map(String.init) ?? key
            if CBUUID(string: servicePart) == serviceId {
                removedDeviceIds.formUnion(map.keys)
            } else {
                kept[key] = map
            }
        }
        subscribersByCharacteristicKey = kept
        return removedDeviceIds
    }
}