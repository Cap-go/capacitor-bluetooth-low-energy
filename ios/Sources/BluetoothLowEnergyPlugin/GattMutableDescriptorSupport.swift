import CoreBluetooth
import Foundation

enum GattMutableDescriptorSupport {
    static func isClientCharacteristicConfiguration(_ uuid: CBUUID) -> Bool {
        uuid == CBUUID(string: CBUUIDClientCharacteristicConfigurationString)
    }

    static func canCreateMutableDescriptor(_ uuid: CBUUID) -> Bool {
        uuid == CBUUID(string: CBUUIDCharacteristicUserDescriptionString)
            || uuid == CBUUID(string: CBUUIDCharacteristicFormatString)
    }

    static func makeDescriptor(uuidString: String, value: Data) throws -> CBMutableDescriptor? {
        let canonicalUuidString = try GattUuidCanonicalization.canonicalUuidString(uuidString)
        let uuid = CBUUID(string: canonicalUuidString)
        if isClientCharacteristicConfiguration(uuid) {
            return nil
        }
        guard canCreateMutableDescriptor(uuid) else {
            return nil
        }
        if uuid == CBUUID(string: CBUUIDCharacteristicUserDescriptionString) {
            guard let text = String(data: value, encoding: .utf8) else {
                throw NSError(
                    domain: "BluetoothLowEnergy",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 for user description descriptor"]
                )
            }
            return CBMutableDescriptor(type: uuid, value: text as NSString)
        }
        return CBMutableDescriptor(type: uuid, value: value)
    }

    static func descriptors(from definitions: [[String: Any]]) throws -> [CBMutableDescriptor] {
        var mutableDescriptors: [CBMutableDescriptor] = []
        for descriptorDef in definitions {
            guard let descriptorUUID = descriptorDef["uuid"] as? String else { continue }
            let descriptorValue: Data
            if let value = descriptorDef["value"] as? [Int] {
                descriptorValue = Data(value.map { UInt8(truncatingIfNeeded: $0) })
            } else {
                descriptorValue = Data()
            }
            if let descriptor = try makeDescriptor(uuidString: descriptorUUID, value: descriptorValue) {
                mutableDescriptors.append(descriptor)
            }
        }
        return mutableDescriptors
    }
}