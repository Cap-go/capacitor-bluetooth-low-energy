import CoreBluetooth
import Foundation

enum GattUuidCanonicalization {
    static func characteristicStorageKey(serviceUUID: String, characteristicUUID: String) throws -> String {
        let service = try canonicalUuidString(serviceUUID)
        let characteristic = try canonicalUuidString(characteristicUUID)
        return "\(service)/\(characteristic)"
    }

    static func canonicalUuidString(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidBluetoothUuid(trimmed) else {
            throw NSError(
                domain: "BluetoothLowEnergy",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "Invalid UUID: \(value)"]
            )
        }
        let coreBluetoothForm = coreBluetoothUuidString(trimmed)
        return canonicalKeyString(for: CBUUID(string: coreBluetoothForm))
    }

    static func serviceCbUuid(_ value: String) throws -> CBUUID {
        CBUUID(string: try canonicalUuidString(value))
    }

    static func coreBluetoothUuidString(_ trimmed: String) -> String {
        if trimmed.count == 32 {
            return hyphenate32HexUuid(trimmed)
        }
        return trimmed
    }

    static func hyphenate32HexUuid(_ value: String) -> String {
        let upper = value.uppercased()
        let start = upper.startIndex
        let index8 = upper.index(start, offsetBy: 8)
        let index12 = upper.index(start, offsetBy: 12)
        let index16 = upper.index(start, offsetBy: 16)
        let index20 = upper.index(start, offsetBy: 20)
        return "\(upper[start..<index8])-\(upper[index8..<index12])-\(upper[index12..<index16])-\(upper[index16..<index20])-\(upper[index20...])"
    }

    static func canonicalKeyString(for uuid: CBUUID) -> String {
        let raw = uuid.uuidString.uppercased()
        if raw.count == 4 {
            return "0000\(raw)-0000-1000-8000-00805F9B34FB"
        }
        if raw.count == 8 {
            return "\(raw)-0000-1000-8000-00805F9B34FB"
        }
        return raw
    }

    static func isValidBluetoothUuid(_ value: String) -> Bool {
        if value.count == 4 {
            return isHex(value, length: 4)
        }
        if value.count == 8 {
            return isHex(value, length: 8)
        }
        if value.count == 32 {
            return isHex(value, length: 32)
        }
        if value.count == 36 {
            return matchesStandardUuid36(value)
        }
        return false
    }

    private static func matchesStandardUuid36(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 5 else {
            return false
        }
        let lengths = [8, 4, 4, 4, 12]
        for (index, part) in parts.enumerated() {
            let partString = String(part)
            guard partString.count == lengths[index], isHex(partString, length: lengths[index]) else {
                return false
            }
        }
        return true
    }

    private static func isHex(_ value: String, length: Int) -> Bool {
        guard value.count == length else {
            return false
        }
        return value.unicodeScalars.allSatisfy { CharacterSet.hexadecimalCharacters.contains($0) }
    }
}

private extension CharacterSet {
    static let hexadecimalCharacters = CharacterSet(charactersIn: "0123456789ABCDEFabcdef")
}
