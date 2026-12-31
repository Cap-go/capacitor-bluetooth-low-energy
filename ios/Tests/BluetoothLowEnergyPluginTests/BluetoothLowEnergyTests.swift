import CoreBluetooth
import XCTest
@testable import BluetoothLowEnergyPlugin

class BluetoothLowEnergyTests: XCTestCase {

    func testAdapterStateEmitterDedupesSameValue() throws {
        var emitter = AdapterStateEmitter()
        XCTAssertTrue(emitter.shouldEmit(enabled: false))
        XCTAssertFalse(emitter.shouldEmit(enabled: false))
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
        XCTAssertFalse(emitter.shouldEmit(enabled: true))
    }

    func testAdapterStateEmitterResetAllowsRepeat() throws {
        var emitter = AdapterStateEmitter()
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
        XCTAssertFalse(emitter.shouldEmit(enabled: true))
        emitter.reset()
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
    }

    func testHyphenless128BitUuidCanonicalizesWithoutCrashing() throws {
        let hyphenless = "0000180D00001000800000805F9B34FB"
        let expected = "0000180D-0000-1000-8000-00805F9B34FB"
        XCTAssertEqual(GattUuidCanonicalization.coreBluetoothUuidString(hyphenless), expected)
        let canonical = try GattUuidCanonicalization.canonicalUuidString(hyphenless)
        XCTAssertEqual(canonical, expected)
        XCTAssertEqual(CBUUID(string: canonical), CBUUID(string: expected))
    }

    func testSkipsClientCharacteristicConfigurationShortUuid() throws {
        XCTAssertNil(try GattMutableDescriptorSupport.makeDescriptor(uuidString: "2902", value: Data()))
        let built = try GattMutableDescriptorSupport.descriptors(from: [["uuid": "2902", "value": [0, 1]]])
        XCTAssertTrue(built.isEmpty)
    }

    func testSkipsClientCharacteristicConfigurationFullUuid() throws {
        let full = "00002902-0000-1000-8000-00805f9b34fb"
        XCTAssertNil(try GattMutableDescriptorSupport.makeDescriptor(uuidString: full, value: Data()))
        let built = try GattMutableDescriptorSupport.descriptors(from: [["uuid": full, "value": [0]]])
        XCTAssertTrue(built.isEmpty)
    }

    func testPreservesUserDescriptionDescriptor() throws {
        let uuid = CBUUIDCharacteristicUserDescriptionString
        let value = Data([0x48, 0x69])
        XCTAssertNotNil(try GattMutableDescriptorSupport.makeDescriptor(uuidString: uuid, value: value))
        let built = try GattMutableDescriptorSupport.descriptors(from: [["uuid": uuid, "value": [0x48, 0x69]]])
        XCTAssertEqual(built.count, 1)
        XCTAssertEqual(built[0].uuid, CBUUID(string: uuid))
        XCTAssertEqual(built[0].value as? String, "Hi")
    }

    func testPreservesPresentationFormatDescriptor() throws {
        let uuid = CBUUIDCharacteristicFormatString
        let value = Data([0x04, 0x00, 0x27, 0xAD, 0x01, 0x00, 0x00])
        XCTAssertNotNil(try GattMutableDescriptorSupport.makeDescriptor(uuidString: uuid, value: value))
        let built = try GattMutableDescriptorSupport.descriptors(from: [["uuid": uuid, "value": [0x04, 0x00, 0x27, 0xAD, 0x01, 0x00, 0x00]]])
        XCTAssertEqual(built.count, 1)
        XCTAssertEqual(built[0].uuid, CBUUID(string: uuid))
    }

    func testRejectsUnsupportedDescriptorUuids() throws {
        for uuid in ["2900", "12345678-1234-1234-1234-1234567890AB"] {
            XCTAssertThrowsError(try GattMutableDescriptorSupport.descriptors(from: [["uuid": uuid, "value": [1]]])) { error in
                XCTAssertEqual((error as NSError).code, 9)
                XCTAssertTrue(error.localizedDescription.contains(uuid))
            }
        }
    }

    func testRejectsDescriptorWithoutUuid() throws {
        XCTAssertThrowsError(try GattMutableDescriptorSupport.descriptors(from: [["value": [1]]])) { error in
            XCTAssertEqual((error as NSError).code, 10)
        }
    }

    func testRejectsInvalidUtf8UserDescription() throws {
        XCTAssertThrowsError(try GattMutableDescriptorSupport.makeDescriptor(uuidString: CBUUIDCharacteristicUserDescriptionString, value: Data([0xFF]))) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, "BluetoothLowEnergy")
            XCTAssertEqual(nsError.code, 6)
        }
        XCTAssertThrowsError(try GattMutableDescriptorSupport.descriptors(from: [
            ["uuid": CBUUIDCharacteristicUserDescriptionString, "value": [255]]
        ])) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.code, 6)
        }
    }

    func testNotificationTargetOmitsDeviceIdNotifiesAllConnected() throws {
        let connected = ["a": 1, "b": 2]
        let result = GattNotificationTarget.resolveCentrals(deviceId: nil, connectedCentrals: connected)
        switch result {
        case .success(let targets):
            XCTAssertEqual(Set(targets), Set([1, 2]))
        case .failure:
            XCTFail("Expected success when deviceId is omitted")
        }
    }

    func testNotificationTargetResolvesKnownDeviceId() throws {
        let connected = ["central-a": "target"]
        let result = GattNotificationTarget.resolveCentrals(deviceId: "central-a", connectedCentrals: connected)
        switch result {
        case .success(let targets):
            XCTAssertEqual(targets, ["target"])
        case .failure:
            XCTFail("Expected success for connected central")
        }
    }

    func testNotificationTargetRejectsUnknownDeviceIdWithoutFallback() throws {
        let connected = ["other-central": "other"]
        let result = GattNotificationTarget.resolveCentrals(deviceId: "missing-central", connectedCentrals: connected)
        switch result {
        case .success:
            XCTFail("Expected failure when deviceId is not connected")
        case .failure(let error):
            XCTAssertEqual(error.localizedDescription, "Central not connected or not subscribed to this characteristic")
            XCTAssertEqual(error.code, 4)
        }
    }

    func testNotificationTargetRejectsUnsubscribedDeviceIdWhenNotTracked() throws {
        let result = GattNotificationTarget.resolveCentrals(deviceId: "was-connected", connectedCentrals: [String: String]())
        switch result {
        case .success:
            XCTFail("Expected failure when no centrals remain tracked")
        case .failure(let error):
            XCTAssertEqual(error.localizedDescription, "Central not connected or not subscribed to this characteristic")
        }
    }

    func testInvalidDescriptorUuidThrowsInsteadOfCrashing() throws {
        XCTAssertThrowsError(try GattMutableDescriptorSupport.makeDescriptor(uuidString: "xyz", value: Data())) { error in
            XCTAssertEqual((error as NSError).code, 7)
        }
    }

    func testHyphenless128BitDescriptorUuidIsAccepted() throws {
        let hyphenless = "0000290100001000800000805f9b34fb"
        let descriptor = try GattMutableDescriptorSupport.makeDescriptor(uuidString: hyphenless, value: Data([0x41]))
        XCTAssertNotNil(descriptor)
        XCTAssertEqual(
            descriptor?.uuid,
            CBUUID(string: CBUUIDCharacteristicUserDescriptionString)
        )
    }

    func testRemoveSubscriptionsMatchesCanonicalServiceUuid() throws {
        var subscriptions = GattCharacteristicSubscriptions<String>()
        let deviceId = "central-1"
        let key = try GattUuidCanonicalization.characteristicStorageKey(serviceUUID: "180D", characteristicUUID: "FFF1")
        subscriptions.subscribe(characteristicKey: key, deviceId: deviceId, central: "peer")
        subscriptions.removeSubscriptions(matchingServiceId: CBUUID(string: "0000180D-0000-1000-8000-00805F9B34FB"))
        XCTAssertFalse(subscriptions.hasSubscription(deviceId: deviceId))
    }

    func testCanonicalCharacteristicKeyResolvesShortAndLongForms() throws {
        let shortKey = try GattUuidCanonicalization.characteristicStorageKey(serviceUUID: "180d", characteristicUUID: "fff1")
        let longKey = try GattUuidCanonicalization.characteristicStorageKey(
            serviceUUID: "0000180D-0000-1000-8000-00805F9B34FB",
            characteristicUUID: "0000FFF1-0000-1000-8000-00805F9B34FB"
        )
        XCTAssertEqual(shortKey, longKey)
    }

    func testMalformedUuidReturnsErrorWithoutCrashing() throws {
        XCTAssertFalse(GattUuidCanonicalization.isValidBluetoothUuid("not-a-uuid"))
        XCTAssertThrowsError(try GattUuidCanonicalization.canonicalUuidString("not-a-uuid")) { error in
            XCTAssertEqual((error as NSError).code, 7)
        }
    }

    func testDuplicateCharacteristicUuidRejectedInServiceStaging() throws {
        let definitions: [[String: Any]] = [
            ["uuid": "fff1", "properties": ["read": true]],
            ["uuid": "0000FFF1-0000-1000-8000-00805F9B34FB", "properties": ["notify": true]]
        ]
        XCTAssertThrowsError(try GattServiceStaging.buildCharacteristics(serviceUUID: "180D", characteristics: definitions)) { error in
            XCTAssertEqual((error as NSError).code, 8)
        }
    }

    func testStagingPreservesJsFacingUuidLabels() throws {
        let definitions: [[String: Any]] = [
            ["uuid": "fff1", "properties": ["read": true]]
        ]
        let (_, _, labels) = try GattServiceStaging.buildCharacteristics(serviceUUID: "180d", characteristics: definitions)
        let key = try GattUuidCanonicalization.characteristicStorageKey(serviceUUID: "180d", characteristicUUID: "fff1")
        XCTAssertEqual(labels[key]?.service, "180d")
        XCTAssertEqual(labels[key]?.characteristic, "fff1")
    }

    func testNotifyValueCommitPreservesPreviousWhenDeliveryFails() throws {
        let previous = Data([1, 2, 3])
        let payload = Data([9, 9])
        XCTAssertEqual(
            GattNotifyValueCommit.valueToStore(afterNotifySucceeded: previous, newValue: payload, notifySucceeded: false),
            previous
        )
        XCTAssertEqual(
            GattNotifyValueCommit.valueToStore(afterNotifySucceeded: previous, newValue: payload, notifySucceeded: true),
            payload
        )
    }
}
