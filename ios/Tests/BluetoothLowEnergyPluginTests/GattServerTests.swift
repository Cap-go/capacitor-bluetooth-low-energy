import CoreBluetooth
import XCTest
@testable import BluetoothLowEnergyPlugin

private struct FakeCentral: GattCentral {
    let identifier = UUID()
    var deviceId: String { identifier.uuidString }
}

private final class FakePeripheralManager: GattPeripheralManaging {
    struct Update {
        let value: Data
        let characteristic: CBMutableCharacteristic
        let deviceIds: Set<String>?
    }

    var state: CBManagerState = .poweredOn
    var updateSucceeds = true
    private(set) var services: [CBMutableService] = []
    private(set) var updates: [Update] = []

    func startAdvertising(_ advertisementData: [String: Any]?) {}
    func stopAdvertising() {}

    func add(_ service: CBMutableService) {
        services.append(service)
    }

    func remove(_ service: CBMutableService) {
        services.removeAll { $0 === service }
    }

    func sendUpdate(_ value: Data, for characteristic: CBMutableCharacteristic, to centrals: [GattCentral]?) -> Bool {
        updates.append(Update(
            value: value,
            characteristic: characteristic,
            deviceIds: centrals.map { Set($0.map { $0.identifier.uuidString }) }
        ))
        return updateSucceeds
    }
}

private final class RecordingPlugin: BluetoothLowEnergyPlugin {
    private(set) var connected: [String] = []
    private(set) var disconnected: [String] = []

    override func emitCentralConnected(deviceId: String) {
        connected.append(deviceId)
    }

    override func emitCentralDisconnected(deviceId: String) {
        disconnected.append(deviceId)
    }
}

/// Drives `BluetoothLowEnergy` itself. Only the Core Bluetooth manager and the event sink are replaced.
class GattServerTests: XCTestCase {
    private let plugin = RecordingPlugin()
    private let manager = FakePeripheralManager()
    private lazy var ble = BluetoothLowEnergy(plugin: plugin, peripheralManager: manager)

    private func addService(_ service: String, characteristics: [[String: Any]]) -> Error? {
        var result: Error?
        let completed = expectation(description: "addGattService")
        ble.addGattService(serviceUUID: service, characteristics: characteristics) { error in
            result = error
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
        return result
    }

    private func addNotifyingService(_ service: String, characteristics: [String] = ["FFF1"]) throws -> [CBMutableCharacteristic] {
        let definitions: [[String: Any]] = characteristics.map {
            ["uuid": $0, "properties": ["notify": true, "read": true], "value": [1, 2, 3]]
        }
        XCTAssertNil(addService(service, characteristics: definitions))
        let added = try XCTUnwrap(manager.services.last)
        return try XCTUnwrap(added.characteristics as? [CBMutableCharacteristic])
    }

    private func removeService(_ service: String) -> Error? {
        var result: Error?
        let completed = expectation(description: "removeGattService")
        ble.removeGattService(serviceUUID: service) { error in
            result = error
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
        return result
    }

    private func notify(_ service: String, characteristic: String = "FFF1", value: [Int] = [9], deviceId: String? = nil) -> Error? {
        var result: Error?
        let completed = expectation(description: "notifyGattCharacteristicChanged")
        ble.notifyGattCharacteristicChanged(
            serviceUUID: service,
            characteristicUUID: characteristic,
            value: value,
            deviceId: deviceId
        ) { error in
            result = error
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
        return result
    }

    // MARK: - Notifications

    func testNotifySuccessSendsToSubscribersAndCommitsValue() throws {
        let characteristic = try addNotifyingService("1810")[0]
        let first = FakeCentral()
        let second = FakeCentral()
        ble.handleSubscribe(central: first, characteristic: characteristic)
        ble.handleSubscribe(central: second, characteristic: characteristic)

        XCTAssertNil(notify("1810"))

        XCTAssertEqual(manager.updates.count, 1)
        XCTAssertTrue(manager.updates[0].characteristic === characteristic)
        XCTAssertEqual(manager.updates[0].value, Data([9]))
        XCTAssertEqual(manager.updates[0].deviceIds, [first.deviceId, second.deviceId])
        XCTAssertEqual(characteristic.value, Data([9]))
    }

    func testNotifyFailureReturnsErrorAndKeepsPreviousValue() throws {
        let characteristic = try addNotifyingService("1810")[0]
        ble.handleSubscribe(central: FakeCentral(), characteristic: characteristic)
        manager.updateSucceeds = false

        XCTAssertEqual((notify("1810") as NSError?)?.code, 3)

        XCTAssertEqual(manager.updates.count, 1)
        XCTAssertEqual(characteristic.value, Data([1, 2, 3]))
    }

    func testNotifySuccessWithoutSubscribersCommitsValue() throws {
        let characteristic = try addNotifyingService("1810")[0]

        XCTAssertNil(notify("1810"))

        XCTAssertEqual(manager.updates.count, 1)
        XCTAssertNil(manager.updates[0].deviceIds)
        XCTAssertEqual(characteristic.value, Data([9]))
    }

    func testNotifyFailureWithoutSubscribersReturnsErrorAndKeepsPreviousValue() throws {
        let characteristic = try addNotifyingService("1810")[0]
        manager.updateSucceeds = false

        XCTAssertEqual((notify("1810") as NSError?)?.code, 3)

        XCTAssertEqual(manager.updates.count, 1)
        XCTAssertEqual(characteristic.value, Data([1, 2, 3]))
    }

    func testTargetedNotifyOnlyReachesRequestedCentral() throws {
        let characteristic = try addNotifyingService("1810")[0]
        let target = FakeCentral()
        ble.handleSubscribe(central: target, characteristic: characteristic)
        ble.handleSubscribe(central: FakeCentral(), characteristic: characteristic)

        XCTAssertNil(notify("1810", deviceId: target.deviceId))

        XCTAssertEqual(manager.updates.map(\.deviceIds), [[target.deviceId]])
    }

    func testUnresolvedNotifyTargetSendsNothingAndKeepsPreviousValue() throws {
        let characteristic = try addNotifyingService("1810")[0]
        ble.handleSubscribe(central: FakeCentral(), characteristic: characteristic)

        XCTAssertEqual((notify("1810", deviceId: "missing") as NSError?)?.code, 4)

        XCTAssertTrue(manager.updates.isEmpty)
        XCTAssertEqual(characteristic.value, Data([1, 2, 3]))
    }

    // MARK: - Subscriptions

    func testPartialUnsubscribeKeepsCentralConnectedForOtherCharacteristic() throws {
        let characteristics = try addNotifyingService("1810", characteristics: ["FFF1", "FFF2"])
        let central = FakeCentral()
        ble.handleSubscribe(central: central, characteristic: characteristics[0])
        ble.handleSubscribe(central: central, characteristic: characteristics[1])
        XCTAssertEqual(plugin.connected, [central.deviceId])

        ble.handleUnsubscribe(central: central, characteristic: characteristics[0])

        XCTAssertTrue(plugin.disconnected.isEmpty)
        XCTAssertEqual((notify("1810", characteristic: "FFF1", deviceId: central.deviceId) as NSError?)?.code, 4)
        XCTAssertNil(notify("1810", characteristic: "FFF2", deviceId: central.deviceId))

        ble.handleUnsubscribe(central: central, characteristic: characteristics[1])
        XCTAssertEqual(plugin.disconnected, [central.deviceId])
    }

    func testServiceRemovalDisconnectsCentralOnlySubscribedToThatService() throws {
        let characteristic = try addNotifyingService("1810")[0]
        let central = FakeCentral()
        ble.handleSubscribe(central: central, characteristic: characteristic)

        XCTAssertNil(removeService("00001810-0000-1000-8000-00805F9B34FB"))

        XCTAssertTrue(manager.services.isEmpty)
        XCTAssertEqual(plugin.disconnected, [central.deviceId])

        // A late unsubscribe callback or a power change must not report the same disconnect again.
        ble.handleUnsubscribe(central: central, characteristic: characteristic)
        ble.handlePeripheralManagerState(.poweredOff)
        XCTAssertEqual(plugin.disconnected, [central.deviceId])
    }

    func testCentralReconnectsAfterServiceRemoval() throws {
        let central = FakeCentral()
        ble.handleSubscribe(central: central, characteristic: try addNotifyingService("1810")[0])
        XCTAssertNil(removeService("1810"))

        ble.handleSubscribe(central: central, characteristic: try addNotifyingService("1810")[0])

        XCTAssertEqual(plugin.connected, [central.deviceId, central.deviceId])
        XCTAssertNil(notify("1810", deviceId: central.deviceId))
    }

    func testServiceRemovalKeepsCentralSubscribedToAnotherService() throws {
        let removed = try addNotifyingService("1810")[0]
        let kept = try addNotifyingService("1820")[0]
        let central = FakeCentral()
        ble.handleSubscribe(central: central, characteristic: removed)
        ble.handleSubscribe(central: central, characteristic: kept)

        XCTAssertNil(removeService("1810"))
        XCTAssertTrue(plugin.disconnected.isEmpty)
        XCTAssertNil(notify("1820", deviceId: central.deviceId))

        ble.handleUnsubscribe(central: central, characteristic: kept)
        XCTAssertEqual(plugin.disconnected, [central.deviceId])
    }

    func testPowerOffDisconnectsCentralsAndClearsServices() throws {
        let central = FakeCentral()
        ble.handleSubscribe(central: central, characteristic: try addNotifyingService("1810")[0])

        ble.handlePeripheralManagerState(.poweredOff)

        XCTAssertEqual(plugin.disconnected, [central.deviceId])
        XCTAssertEqual((notify("1810") as NSError?)?.code, 2)
    }

    // MARK: - Service setup

    func testNotifyingAndIndicatingCharacteristicsHaveNoManualCccd() throws {
        XCTAssertNil(addService("180D", characteristics: [
            ["uuid": "FFF1", "properties": ["notify": true], "descriptors": [["uuid": "2902", "value": [1, 0]]]],
            ["uuid": "FFF2", "properties": ["indicate": true]]
        ]))

        let characteristics = try XCTUnwrap(manager.services.first?.characteristics)
        XCTAssertEqual(characteristics.count, 2)
        for characteristic in characteristics {
            XCTAssertTrue((characteristic.descriptors ?? []).isEmpty)
        }
    }

    func testRejectedDescriptorLeavesNoPartialService() throws {
        let valid: [String: Any] = ["uuid": "FFF1", "properties": ["read": true]]
        let unsupported: [String: Any] = [
            "uuid": "FFF2",
            "properties": ["read": true],
            "descriptors": [["uuid": "12345678-1234-1234-1234-1234567890AB"]]
        ]

        XCTAssertEqual((addService("180D", characteristics: [valid, unsupported]) as NSError?)?.code, 9)

        XCTAssertTrue(manager.services.isEmpty)
        XCTAssertEqual((notify("180D") as NSError?)?.code, 2)
        XCTAssertNil(addService("180D", characteristics: [valid]))
    }
}
