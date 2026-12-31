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

    /// Returns `nil` only for the client characteristic configuration descriptor (2902), which Core Bluetooth manages itself.
    /// Core Bluetooth can only publish 2901 and 2904 descriptors, so any other UUID throws.
    static func makeDescriptor(uuidString: String, value: Data) throws -> CBMutableDescriptor? {
        let canonicalUuidString = try GattUuidCanonicalization.canonicalUuidString(uuidString)
        let uuid = CBUUID(string: canonicalUuidString)
        if isClientCharacteristicConfiguration(uuid) {
            return nil
        }
        guard canCreateMutableDescriptor(uuid) else {
            throw NSError(
                domain: "BluetoothLowEnergy",
                code: 9,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported descriptor UUID on iOS: \(uuidString). Only 2901 and 2904 can be added"]
            )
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
            guard let descriptorUUID = descriptorDef["uuid"] as? String else {
                throw NSError(
                    domain: "BluetoothLowEnergy",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid descriptor definition"]
                )
            }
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
