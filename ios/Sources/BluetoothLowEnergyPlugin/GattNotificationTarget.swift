import Foundation

enum GattNotificationTarget {
    static func resolveCentrals<T>(deviceId: String?, connectedCentrals: [String: T]) -> Result<[T], NSError> {
        if let deviceId = deviceId {
            guard let central = connectedCentrals[deviceId] else {
                return .failure(NSError(
                    domain: "BluetoothLowEnergy",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "Central not connected"]
                ))
            }
            return .success([central])
        }
        return .success(Array(connectedCentrals.values))
    }
}