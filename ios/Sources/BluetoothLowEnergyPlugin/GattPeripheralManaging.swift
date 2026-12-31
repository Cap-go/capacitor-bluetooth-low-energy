import CoreBluetooth
import Foundation

/// The parts of `CBCentral` the GATT server uses. `CBCentral` has no public initializer, so tests supply their own.
protocol GattCentral {
    var identifier: UUID { get }
}

extension CBCentral: GattCentral {}

/// The parts of `CBPeripheralManager` the GATT server uses.
protocol GattPeripheralManaging: AnyObject {
    var state: CBManagerState { get }
    func startAdvertising(_ advertisementData: [String: Any]?)
    func stopAdvertising()
    func add(_ service: CBMutableService)
    func remove(_ service: CBMutableService)

    /// Sends to every subscriber when `centrals` is `nil`. Returns `false` when the update was not sent.
    func sendUpdate(_ value: Data, for characteristic: CBMutableCharacteristic, to centrals: [GattCentral]?) -> Bool
}

extension CBPeripheralManager: GattPeripheralManaging {
    func sendUpdate(_ value: Data, for characteristic: CBMutableCharacteristic, to centrals: [GattCentral]?) -> Bool {
        guard let centrals = centrals else {
            return updateValue(value, for: characteristic, onSubscribedCentrals: nil)
        }
        let targets = centrals.compactMap { $0 as? CBCentral }
        // An incomplete target list must not be reported as delivered.
        guard targets.count == centrals.count else {
            return false
        }
        return updateValue(value, for: characteristic, onSubscribedCentrals: targets)
    }
}
