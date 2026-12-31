import CoreBluetooth
import Foundation

enum GattServiceStaging {
    static func buildCharacteristics(
        serviceUUID: String,
        characteristics: [[String: Any]]
    ) throws -> (
        staged: [String: CBMutableCharacteristic],
        list: [CBMutableCharacteristic],
        jsLabels: [String: (service: String, characteristic: String)]
    ) {
        let serviceCanonical = try GattUuidCanonicalization.canonicalUuidString(serviceUUID)
        var staged: [String: CBMutableCharacteristic] = [:]
        var jsLabels: [String: (service: String, characteristic: String)] = [:]
        var mutableCharacteristics: [CBMutableCharacteristic] = []
        for characteristicDef in characteristics {
            guard let characteristicUUID = characteristicDef["uuid"] as? String,
                  let propertiesDict = characteristicDef["properties"] as? [String: Bool] else {
                throw NSError(domain: "BluetoothLowEnergy", code: 5, userInfo: [NSLocalizedDescriptionKey: "Invalid characteristic definition"])
            }

            let characteristicCanonical = try GattUuidCanonicalization.canonicalUuidString(characteristicUUID)
            let key = "\(serviceCanonical)/\(characteristicCanonical)"
            if staged[key] != nil {
                throw NSError(
                    domain: "BluetoothLowEnergy",
                    code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "Duplicate characteristic UUID in service"]
                )
            }

            var properties: CBCharacteristicProperties = []
            if propertiesDict["broadcast"] == true { properties.insert(.broadcast) }
            if propertiesDict["read"] == true { properties.insert(.read) }
            if propertiesDict["writeWithoutResponse"] == true { properties.insert(.writeWithoutResponse) }
            if propertiesDict["write"] == true { properties.insert(.write) }
            if propertiesDict["notify"] == true { properties.insert(.notify) }
            if propertiesDict["indicate"] == true { properties.insert(.indicate) }
            if propertiesDict["authenticatedSignedWrites"] == true { properties.insert(.authenticatedSignedWrites) }
            if propertiesDict["extendedProperties"] == true { properties.insert(.extendedProperties) }

            var permissions: CBAttributePermissions = []
            if propertiesDict["read"] == true { permissions.insert(.readable) }
            if propertiesDict["write"] == true || propertiesDict["writeWithoutResponse"] == true { permissions.insert(.writeable) }

            let characteristic = CBMutableCharacteristic(
                type: CBUUID(string: characteristicCanonical),
                properties: properties,
                value: nil,
                permissions: permissions
            )
            if let value = characteristicDef["value"] as? [Int] {
                characteristic.value = Data(value.map { UInt8(truncatingIfNeeded: $0) })
            }

            if let descriptors = characteristicDef["descriptors"] as? [[String: Any]] {
                let built = try GattMutableDescriptorSupport.descriptors(from: descriptors)
                if !built.isEmpty {
                    characteristic.descriptors = built
                }
            }

            staged[key] = characteristic
            jsLabels[key] = (service: serviceUUID, characteristic: characteristicUUID)
            mutableCharacteristics.append(characteristic)
        }
        return (staged, mutableCharacteristics, jsLabels)
    }
}
