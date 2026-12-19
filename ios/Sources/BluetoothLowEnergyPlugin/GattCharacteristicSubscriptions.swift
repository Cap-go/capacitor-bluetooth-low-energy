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
        let prefix = serviceUUID + "/"
        subscribersByCharacteristicKey = subscribersByCharacteristicKey.filter { !$0.key.hasPrefix(prefix) }
    }
}