import Foundation
import CoreBluetooth

// swiftlint:disable type_body_length file_length function_parameter_count for_where
public class BluetoothLowEnergy: NSObject {
    fileprivate weak var plugin: BluetoothLowEnergyPlugin?
    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var localGattServices: [CBUUID: CBMutableService] = [:]
    private var localGattCharacteristics: [String: CBMutableCharacteristic] = [:]
    private var characteristicJsLabels: [String: (service: String, characteristic: String)] = [:]
    private var connectedCentrals: [String: CBCentral] = [:]
    private var characteristicSubscriptions = GattCharacteristicSubscriptions<CBCentral>()

    private var discoveredPeripherals: [String: CBPeripheral] = [:]
    private var connectedPeripherals: [String: CBPeripheral] = [:]
    private var peripheralDelegates: [String: PeripheralDelegate] = [:]

    private var scanCallback: ((Error?) -> Void)?
    private var connectCallbacks: [String: (Error?) -> Void] = [:]
    private var disconnectCallbacks: [String: (Error?) -> Void] = [:]
    fileprivate var discoverServicesCallbacks: [String: (Error?) -> Void] = [:]
    fileprivate var readCharacteristicCallbacks: [String: (Result<[Int], Error>) -> Void] = [:]
    fileprivate var writeCharacteristicCallbacks: [String: (Error?) -> Void] = [:]
    fileprivate var notifyCallbacks: [String: (Error?) -> Void] = [:]
    fileprivate var readDescriptorCallbacks: [String: (Result<[Int], Error>) -> Void] = [:]
    fileprivate var writeDescriptorCallbacks: [String: (Error?) -> Void] = [:]
    fileprivate var readRssiCallbacks: [String: (Result<Int, Error>) -> Void] = [:]

    private var scanTimer: Timer?
    private var allowDuplicates = false
    private var mode: String = "central"
    private var adapterStateEmitter = AdapterStateEmitter()

    init(plugin: BluetoothLowEnergyPlugin) {
        self.plugin = plugin
        super.init()
    }

    func initialize(mode: String, showPowerAlert: Bool, completion: @escaping (Error?) -> Void) {
        // Same serial (main) queue as the GATT server entry points, so calls keep JS order.
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.initializeOnMain(mode: mode, showPowerAlert: showPowerAlert, completion: completion)
        }
    }

    private func initializeOnMain(mode: String, showPowerAlert: Bool, completion: @escaping (Error?) -> Void) {
        self.mode = mode

        if mode == "peripheral" {
            let options: [String: Any] = [
                CBPeripheralManagerOptionShowPowerAlertKey: showPowerAlert
            ]
            peripheralManager = CBPeripheralManager(delegate: self, queue: nil, options: options)
        } else {
            let options: [String: Any] = [
                CBCentralManagerOptionShowPowerAlertKey: showPowerAlert
            ]
            centralManager = CBCentralManager(delegate: self, queue: nil, options: options)
        }

        // Wait for the manager to be ready
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            completion(nil)
        }
    }

    func isAvailable() -> Bool {
        readOnPeripheralQueue { self.isAvailableOnMain() }
    }

    private func isAvailableOnMain() -> Bool {
        if mode == "peripheral" {
            return peripheralManager?.state != .unsupported
        }
        return centralManager?.state != .unsupported
    }

    func isEnabled() -> Bool {
        readOnPeripheralQueue { self.isEnabledOnMain() }
    }

    private func isEnabledOnMain() -> Bool {
        if mode == "peripheral" {
            return peripheralManager?.state == .poweredOn
        }
        return centralManager?.state == .poweredOn
    }

    func getPermissionStatus() -> String {
        switch CBCentralManager.authorization {
        case .allowedAlways:
            return "granted"
        case .denied:
            return "denied"
        case .restricted:
            return "denied"
        case .notDetermined:
            return "prompt"
        @unknown default:
            return "prompt"
        }
    }

    func requestPermissions(completion: @escaping (String) -> Void) {
        runOnPeripheralQueue { [weak self] in
            self?.requestPermissionsOnMain(completion: completion)
        }
    }

    private func requestPermissionsOnMain(completion: @escaping (String) -> Void) {
        // Initializing the central manager triggers the permission prompt
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: nil)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            completion(self.getPermissionStatus())
        }
    }

    func startScan(services: [CBUUID]?, timeout: Double, allowDuplicates: Bool, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.startScanOnMain(services: services, timeout: timeout, allowDuplicates: allowDuplicates, completion: completion)
        }
    }

    private func startScanOnMain(services: [CBUUID]?, timeout: Double, allowDuplicates: Bool, completion: @escaping (Error?) -> Void) {
        guard let centralManager = centralManager else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Central manager not initialized"]))
            return
        }

        guard centralManager.state == .poweredOn else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Bluetooth is not powered on"]))
            return
        }

        self.allowDuplicates = allowDuplicates
        scanCallback = completion

        var options: [String: Any] = [:]
        if allowDuplicates {
            options[CBCentralManagerScanOptionAllowDuplicatesKey] = true
        }

        centralManager.scanForPeripherals(withServices: services, options: options)

        scanTimer?.invalidate()
        scanTimer = nil
        if timeout > 0 {
            scanTimer = Timer.scheduledTimer(withTimeInterval: timeout / 1000.0, repeats: false) { [weak self] _ in
                self?.stopScan()
            }
        }

        completion(nil)
    }

    func stopScan() {
        runOnPeripheralQueue { [weak self] in
            self?.stopScanOnMain()
        }
    }

    private func stopScanOnMain() {
        scanTimer?.invalidate()
        scanTimer = nil
        centralManager?.stopScan()
    }

    func connect(deviceId: String, autoConnect: Bool, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.connectOnMain(deviceId: deviceId, autoConnect: autoConnect, completion: completion)
        }
    }

    private func connectOnMain(deviceId: String, autoConnect: Bool, completion: @escaping (Error?) -> Void) {
        guard let peripheral = discoveredPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 3, userInfo: [NSLocalizedDescriptionKey: "Device not found"]))
            return
        }

        connectCallbacks[deviceId] = completion

        var options: [String: Any]?
        if autoConnect {
            options = [CBConnectPeripheralOptionNotifyOnConnectionKey: true]
        }

        centralManager?.connect(peripheral, options: options)
    }

    func disconnect(deviceId: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.disconnectOnMain(deviceId: deviceId, completion: completion)
        }
    }

    private func disconnectOnMain(deviceId: String, completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(nil)
            return
        }

        disconnectCallbacks[deviceId] = completion
        centralManager?.cancelPeripheralConnection(peripheral)
    }

    func discoverServices(deviceId: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.discoverServicesOnMain(deviceId: deviceId, completion: completion)
        }
    }

    private func discoverServicesOnMain(deviceId: String, completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"]))
            return
        }

        discoverServicesCallbacks[deviceId] = completion
        peripheral.discoverServices(nil)
    }

    func getServices(deviceId: String) -> [[String: Any]] {
        readOnPeripheralQueue { self.getServicesOnMain(deviceId: deviceId) }
    }

    private func getServicesOnMain(deviceId: String) -> [[String: Any]] {
        guard let peripheral = connectedPeripherals[deviceId],
              let services = peripheral.services else {
            return []
        }

        return services.map { service in
            var serviceDict: [String: Any] = [
                "uuid": service.uuid.uuidString
            ]

            if let characteristics = service.characteristics {
                serviceDict["characteristics"] = characteristics.map { characteristic in
                    var charDict: [String: Any] = [
                        "uuid": characteristic.uuid.uuidString,
                        "properties": [
                            "broadcast": characteristic.properties.contains(.broadcast),
                            "read": characteristic.properties.contains(.read),
                            "writeWithoutResponse": characteristic.properties.contains(.writeWithoutResponse),
                            "write": characteristic.properties.contains(.write),
                            "notify": characteristic.properties.contains(.notify),
                            "indicate": characteristic.properties.contains(.indicate),
                            "authenticatedSignedWrites": characteristic.properties.contains(.authenticatedSignedWrites),
                            "extendedProperties": characteristic.properties.contains(.extendedProperties)
                        ]
                    ]

                    if let descriptors = characteristic.descriptors {
                        charDict["descriptors"] = descriptors.map { descriptor in
                            ["uuid": descriptor.uuid.uuidString]
                        }
                    } else {
                        charDict["descriptors"] = []
                    }

                    return charDict
                }
            } else {
                serviceDict["characteristics"] = []
            }

            return serviceDict
        }
    }

    func getConnectedDevices() -> [[String: Any]] {
        readOnPeripheralQueue { self.getConnectedDevicesOnMain() }
    }

    private func getConnectedDevicesOnMain() -> [[String: Any]] {
        return connectedPeripherals.map { (deviceId, peripheral) in
            [
                "deviceId": deviceId,
                "name": peripheral.name as Any
            ]
        }
    }

    func readCharacteristic(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Result<[Int], Error>) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.readCharacteristicOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, completion: completion)
        }
    }

    private func readCharacteristicOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Result<[Int], Error>) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(.failure(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"])))
            return
        }

        guard let characteristic = findCharacteristic(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) else {
            completion(.failure(NSError(domain: "BluetoothLowEnergy", code: 5, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"])))
            return
        }

        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"
        readCharacteristicCallbacks[key] = completion
        peripheral.readValue(for: characteristic)
    }

    func writeCharacteristic(deviceId: String, serviceUUID: String, characteristicUUID: String, value: [UInt8], writeType: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.writeCharacteristicOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, value: value, writeType: writeType, completion: completion)
        }
    }

    private func writeCharacteristicOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, value: [UInt8], writeType: String, completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"]))
            return
        }

        guard let characteristic = findCharacteristic(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 5, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"]))
            return
        }

        let data = Data(value)
        let type: CBCharacteristicWriteType = writeType == "withoutResponse" ? .withoutResponse : .withResponse

        if type == .withResponse {
            let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"
            writeCharacteristicCallbacks[key] = completion
        }

        peripheral.writeValue(data, for: characteristic, type: type)

        if type == .withoutResponse {
            completion(nil)
        }
    }

    func startCharacteristicNotifications(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.startCharacteristicNotificationsOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, completion: completion)
        }
    }

    private func startCharacteristicNotificationsOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"]))
            return
        }

        guard let characteristic = findCharacteristic(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 5, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"]))
            return
        }

        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"
        notifyCallbacks[key] = completion
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func stopCharacteristicNotifications(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.stopCharacteristicNotificationsOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, completion: completion)
        }
    }

    private func stopCharacteristicNotificationsOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"]))
            return
        }

        guard let characteristic = findCharacteristic(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 5, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"]))
            return
        }

        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"
        notifyCallbacks[key] = completion
        peripheral.setNotifyValue(false, for: characteristic)
    }

    func readDescriptor(deviceId: String, serviceUUID: String, characteristicUUID: String, descriptorUUID: String, completion: @escaping (Result<[Int], Error>) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.readDescriptorOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, descriptorUUID: descriptorUUID, completion: completion)
        }
    }

    private func readDescriptorOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, descriptorUUID: String, completion: @escaping (Result<[Int], Error>) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(.failure(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"])))
            return
        }

        guard let descriptor = findDescriptor(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, descriptorUUID: descriptorUUID) else {
            completion(.failure(NSError(domain: "BluetoothLowEnergy", code: 6, userInfo: [NSLocalizedDescriptionKey: "Descriptor not found"])))
            return
        }

        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)-\(descriptorUUID)"
        readDescriptorCallbacks[key] = completion
        peripheral.readValue(for: descriptor)
    }

    func writeDescriptor(deviceId: String, serviceUUID: String, characteristicUUID: String, descriptorUUID: String, value: [UInt8], completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.writeDescriptorOnMain(deviceId: deviceId, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, descriptorUUID: descriptorUUID, value: value, completion: completion)
        }
    }

    private func writeDescriptorOnMain(deviceId: String, serviceUUID: String, characteristicUUID: String, descriptorUUID: String, value: [UInt8], completion: @escaping (Error?) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"]))
            return
        }

        guard let descriptor = findDescriptor(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, descriptorUUID: descriptorUUID) else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 6, userInfo: [NSLocalizedDescriptionKey: "Descriptor not found"]))
            return
        }

        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)-\(descriptorUUID)"
        writeDescriptorCallbacks[key] = completion
        peripheral.writeValue(Data(value), for: descriptor)
    }

    func readRssi(deviceId: String, completion: @escaping (Result<Int, Error>) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.readRssiOnMain(deviceId: deviceId, completion: completion)
        }
    }

    private func readRssiOnMain(deviceId: String, completion: @escaping (Result<Int, Error>) -> Void) {
        guard let peripheral = connectedPeripherals[deviceId] else {
            completion(.failure(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Device not connected"])))
            return
        }

        readRssiCallbacks[deviceId] = completion
        peripheral.readRSSI()
    }

    func getMtu(deviceId: String) -> Int {
        readOnPeripheralQueue { self.getMtuOnMain(deviceId: deviceId) }
    }

    private func getMtuOnMain(deviceId: String) -> Int {
        guard let peripheral = connectedPeripherals[deviceId] else {
            return 20
        }
        return peripheral.maximumWriteValueLength(for: .withoutResponse) + 3
    }

    func startAdvertising(name: String?, services: [CBUUID]?, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.startAdvertisingOnMain(name: name, services: services, completion: completion)
        }
    }

    private func startAdvertisingOnMain(name: String?, services: [CBUUID]?, completion: @escaping (Error?) -> Void) {
        guard let peripheralManager = peripheralManager else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Peripheral manager not initialized"]))
            return
        }

        guard peripheralManager.state == .poweredOn else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Bluetooth is not powered on"]))
            return
        }

        var advertisementData: [String: Any] = [:]
        if let name = name {
            advertisementData[CBAdvertisementDataLocalNameKey] = name
        }
        if let services = services {
            advertisementData[CBAdvertisementDataServiceUUIDsKey] = services
        }

        peripheralManager.startAdvertising(advertisementData)
        completion(nil)
    }

    // GATT server state is also mutated by CBPeripheralManagerDelegate callbacks on the main queue
    // (peripheral manager queue is nil), so serialize plugin calls onto the main queue too.
    private func readOnPeripheralQueue<T>(_ block: () -> T) -> T {
        if Thread.isMainThread {
            return block()
        }
        return DispatchQueue.main.sync(execute: block)
    }

    private func runOnPeripheralQueue(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    func addGattService(serviceUUID: String, characteristics: [[String: Any]], completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.addGattServiceOnMain(serviceUUID: serviceUUID, characteristics: characteristics, completion: completion)
        }
    }

    func removeGattService(serviceUUID: String, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.removeGattServiceOnMain(serviceUUID: serviceUUID, completion: completion)
        }
    }

    func setGattCharacteristicValue(serviceUUID: String, characteristicUUID: String, value: [Int], completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.setGattCharacteristicValueOnMain(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, value: value, completion: completion)
        }
    }

    func notifyGattCharacteristicChanged(serviceUUID: String, characteristicUUID: String, value: [Int], deviceId: String?, completion: @escaping (Error?) -> Void) {
        runOnPeripheralQueue { [weak self] in
            guard let self = self else { return }
            self.notifyGattCharacteristicChangedOnMain(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, value: value, deviceId: deviceId, completion: completion)
        }
    }

    func stopAdvertising() {
        runOnPeripheralQueue { [weak self] in
            self?.peripheralManager?.stopAdvertising()
        }
    }

    private func addGattServiceOnMain(serviceUUID: String, characteristics: [[String: Any]], completion: @escaping (Error?) -> Void) {
        guard mode == "peripheral" else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "GATT server is only available in peripheral mode"]))
            return
        }
        guard let peripheralManager = peripheralManager else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Peripheral manager not initialized"]))
            return
        }
        guard peripheralManager.state == .poweredOn else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 3, userInfo: [NSLocalizedDescriptionKey: "Bluetooth is not powered on"]))
            return
        }

        let serviceId: CBUUID
        do {
            serviceId = try GattUuidCanonicalization.serviceCbUuid(serviceUUID)
        } catch {
            completion(error)
            return
        }
        if localGattServices[serviceId] != nil {
            completion(NSError(domain: "BluetoothLowEnergy", code: 4, userInfo: [NSLocalizedDescriptionKey: "Service already exists"]))
            return
        }

        let staged: [String: CBMutableCharacteristic]
        let mutableCharacteristics: [CBMutableCharacteristic]
        let jsLabels: [String: (service: String, characteristic: String)]
        do {
            (staged, mutableCharacteristics, jsLabels) = try GattServiceStaging.buildCharacteristics(
                serviceUUID: serviceUUID,
                characteristics: characteristics
            )
        } catch {
            completion(error)
            return
        }

        let service = CBMutableService(type: serviceId, primary: true)
        service.characteristics = mutableCharacteristics
        for (key, characteristic) in staged {
            localGattCharacteristics[key] = characteristic
            characteristicJsLabels[key] = jsLabels[key]
        }
        localGattServices[serviceId] = service
        peripheralManager.add(service)
        completion(nil)
    }

    private func removeGattServiceOnMain(serviceUUID: String, completion: @escaping (Error?) -> Void) {
        guard let peripheralManager = peripheralManager else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Peripheral manager not initialized"]))
            return
        }
        let serviceId: CBUUID
        do {
            serviceId = try GattUuidCanonicalization.serviceCbUuid(serviceUUID)
        } catch {
            completion(error)
            return
        }
        guard let service = localGattServices.removeValue(forKey: serviceId) else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Service not found"]))
            return
        }
        localGattCharacteristics = localGattCharacteristics.filter { key, _ in
            let servicePart = key.split(separator: "/", maxSplits: 1).first.map(String.init) ?? key
            return CBUUID(string: servicePart) != serviceId
        }
        characteristicJsLabels = characteristicJsLabels.filter { key, _ in
            let servicePart = key.split(separator: "/", maxSplits: 1).first.map(String.init) ?? key
            return CBUUID(string: servicePart) != serviceId
        }
        GattServiceRemovalCleanup.clearSubscriptionsForRemovedService(
            serviceId: serviceId,
            subscriptions: &characteristicSubscriptions
        )
        peripheralManager.remove(service)
        completion(nil)
    }

    private func setGattCharacteristicValueOnMain(serviceUUID: String, characteristicUUID: String, value: [Int], completion: @escaping (Error?) -> Void) {
        guard let characteristic = lookupLocalCharacteristic(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, completion: completion) else {
            return
        }
        characteristic.value = Data(value.map { UInt8(truncatingIfNeeded: $0) })
        completion(nil)
    }

    private func notifyGattCharacteristicChangedOnMain(serviceUUID: String, characteristicUUID: String, value: [Int], deviceId: String?, completion: @escaping (Error?) -> Void) {
        guard let peripheralManager = peripheralManager else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Peripheral manager not initialized"]))
            return
        }
        let storageKey: String
        do {
            storageKey = try GattUuidCanonicalization.characteristicStorageKey(
                serviceUUID: serviceUUID,
                characteristicUUID: characteristicUUID
            )
        } catch {
            completion(error)
            return
        }
        guard let characteristic = localGattCharacteristics[storageKey] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"]))
            return
        }
        let data = Data(value.map { UInt8(truncatingIfNeeded: $0) })
        let previousValue = characteristic.value
        let centrals: [CBCentral]
        let subscribed = characteristicSubscriptions.subscribers(forCharacteristicKey: storageKey)
        switch GattNotificationTarget.resolveCentrals(deviceId: deviceId, connectedCentrals: subscribed) {
        case .success(let resolved):
            centrals = resolved
        case .failure(let error):
            completion(error)
            return
        }
        let indicate = characteristic.properties.contains(.indicate)
        let notifySucceeded = peripheralManager.updateValue(data, for: characteristic, onSubscribedCentrals: centrals.isEmpty ? nil : centrals)
        if !notifySucceeded {
            completion(NSError(domain: "BluetoothLowEnergy", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to notify characteristic change"]))
            return
        }
        characteristic.value = GattNotifyValueCommit.valueToStore(
            afterNotifySucceeded: previousValue,
            newValue: data,
            notifySucceeded: true
        )
        _ = indicate
        completion(nil)
    }

    private func lookupLocalCharacteristic(
        serviceUUID: String,
        characteristicUUID: String,
        completion: @escaping (Error?) -> Void
    ) -> CBMutableCharacteristic? {
        let storageKey: String
        do {
            storageKey = try GattUuidCanonicalization.characteristicStorageKey(
                serviceUUID: serviceUUID,
                characteristicUUID: characteristicUUID
            )
        } catch {
            completion(error)
            return nil
        }
        guard let characteristic = localGattCharacteristics[storageKey] else {
            completion(NSError(domain: "BluetoothLowEnergy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Characteristic not found"]))
            return nil
        }
        return characteristic
    }

    private func trackCentralConnection(_ central: CBCentral) {
        let deviceId = central.identifier.uuidString
        if connectedCentrals[deviceId] == nil {
            connectedCentrals[deviceId] = central
            plugin?.emitCentralConnected(deviceId: deviceId)
        }
    }

    private func storageKey(for characteristic: CBMutableCharacteristic) -> String? {
        for (key, value) in localGattCharacteristics where value === characteristic {
            return key
        }
        return nil
    }

    private func characteristicInfo(for characteristic: CBMutableCharacteristic) -> (service: String, characteristic: String)? {
        guard let key = storageKey(for: characteristic) else {
            return nil
        }
        return characteristicJsLabels[key]
    }

    // MARK: - Private Helpers

    private func findCharacteristic(peripheral: CBPeripheral, serviceUUID: String, characteristicUUID: String) -> CBCharacteristic? {
        guard let services = peripheral.services else { return nil }

        let targetServiceUUID = CBUUID(string: serviceUUID)
        let targetCharacteristicUUID = CBUUID(string: characteristicUUID)

        for service in services {
            if service.uuid == targetServiceUUID {
                if let characteristics = service.characteristics {
                    for characteristic in characteristics where characteristic.uuid == targetCharacteristicUUID {
                        return characteristic
                    }
                }
            }
        }
        return nil
    }

    private func findDescriptor(peripheral: CBPeripheral, serviceUUID: String, characteristicUUID: String, descriptorUUID: String) -> CBDescriptor? {
        guard let characteristic = findCharacteristic(peripheral: peripheral, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) else {
            return nil
        }

        let targetDescriptorUUID = CBUUID(string: descriptorUUID)

        if let descriptors = characteristic.descriptors {
            for descriptor in descriptors where descriptor.uuid == targetDescriptorUUID {
                return descriptor
            }
        }
        return nil
    }

    private func dataToIntArray(_ data: Data?) -> [Int] {
        guard let data = data else { return [] }
        return data.map { Int($0) }
    }

    private func emitAdapterStateIfNeeded(enabled: Bool) {
        if adapterStateEmitter.shouldEmit(enabled: enabled) {
            plugin?.emitAdapterStateChanged(enabled: enabled)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothLowEnergy: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard mode != "peripheral" else {
            return
        }
        emitAdapterStateIfNeeded(enabled: central.state == .poweredOn)
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let deviceId = peripheral.identifier.uuidString
        discoveredPeripherals[deviceId] = peripheral

        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        var device: [String: Any] = [
            "deviceId": deviceId,
            "name": name as Any,
            "rssi": RSSI.intValue
        ]

        if let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            device["manufacturerData"] = manufacturerData.map { String(format: "%02x", $0) }.joined()
        } else if let manufacturerDict = advertisementData[CBAdvertisementDataManufacturerDataKey] as? [NSNumber: Data],
                  let entry = manufacturerDict.first {
            var data = Data()
            var companyId = entry.key.uint16Value.littleEndian
            withUnsafeBytes(of: &companyId) { data.append(contentsOf: $0) }
            data.append(entry.value)
            device["manufacturerData"] = data.map { String(format: "%02x", $0) }.joined()
        }

        if let serviceUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            device["serviceUuids"] = serviceUUIDs.map { $0.uuidString }
        }

        plugin?.emitDeviceScanned(device: device)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let deviceId = peripheral.identifier.uuidString
        connectedPeripherals[deviceId] = peripheral

        let delegate = PeripheralDelegate(ble: self, deviceId: deviceId)
        peripheralDelegates[deviceId] = delegate
        peripheral.delegate = delegate

        connectCallbacks[deviceId]?(nil)
        connectCallbacks.removeValue(forKey: deviceId)

        plugin?.emitDeviceConnected(deviceId: deviceId)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let deviceId = peripheral.identifier.uuidString
        let err = error ?? NSError(domain: "BluetoothLowEnergy", code: 7, userInfo: [NSLocalizedDescriptionKey: "Failed to connect"])
        connectCallbacks[deviceId]?(err)
        connectCallbacks.removeValue(forKey: deviceId)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let deviceId = peripheral.identifier.uuidString
        connectedPeripherals.removeValue(forKey: deviceId)
        peripheralDelegates.removeValue(forKey: deviceId)

        disconnectCallbacks[deviceId]?(error)
        disconnectCallbacks.removeValue(forKey: deviceId)

        plugin?.emitDeviceDisconnected(deviceId: deviceId)
    }
}

// MARK: - CBPeripheralManagerDelegate

extension BluetoothLowEnergy: CBPeripheralManagerDelegate {
    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state != .poweredOn {
            localGattServices.removeAll()
            localGattCharacteristics.removeAll()
            characteristicJsLabels.removeAll()
            for deviceId in Array(connectedCentrals.keys) {
                plugin?.emitCentralDisconnected(deviceId: deviceId)
            }
            connectedCentrals.removeAll()
            characteristicSubscriptions.removeAll()
        }
        emitAdapterStateIfNeeded(enabled: peripheral.state == .poweredOn)
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let deviceId = central.identifier.uuidString
        let wasConnected = connectedCentrals[deviceId] != nil
        connectedCentrals[deviceId] = central
        if let mutable = characteristic as? CBMutableCharacteristic, let key = storageKey(for: mutable) {
            characteristicSubscriptions.subscribe(
                characteristicKey: key,
                deviceId: deviceId,
                central: central
            )
        }
        if !wasConnected {
            plugin?.emitCentralConnected(deviceId: deviceId)
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        let deviceId = central.identifier.uuidString
        if let mutable = characteristic as? CBMutableCharacteristic, let key = storageKey(for: mutable) {
            characteristicSubscriptions.unsubscribe(characteristicKey: key, deviceId: deviceId)
        }
        if !characteristicSubscriptions.hasSubscription(deviceId: deviceId) {
            connectedCentrals.removeValue(forKey: deviceId)
            plugin?.emitCentralDisconnected(deviceId: deviceId)
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard let mutableCharacteristic = request.characteristic as? CBMutableCharacteristic else {
            peripheral.respond(to: request, withResult: .attributeNotFound)
            return
        }

        trackCentralConnection(request.central)
        if let info = characteristicInfo(for: mutableCharacteristic) {
            plugin?.emitGattCharacteristicReadRequest(
                deviceId: request.central.identifier.uuidString,
                service: info.service,
                characteristic: info.characteristic
            )
        }

        request.value = mutableCharacteristic.value
        peripheral.respond(to: request, withResult: .success)
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            guard let mutableCharacteristic = request.characteristic as? CBMutableCharacteristic else {
                peripheral.respond(to: request, withResult: .attributeNotFound)
                continue
            }

            trackCentralConnection(request.central)
            if let value = request.value {
                mutableCharacteristic.value = value
                if let info = characteristicInfo(for: mutableCharacteristic) {
                    plugin?.emitGattCharacteristicWriteRequest(
                        deviceId: request.central.identifier.uuidString,
                        service: info.service,
                        characteristic: info.characteristic,
                        value: value.map { Int($0) }
                    )
                }
            }

            if request.characteristic.properties.contains(.write) {
                peripheral.respond(to: request, withResult: .success)
            }
        }
    }
}

// MARK: - PeripheralDelegate

class PeripheralDelegate: NSObject, CBPeripheralDelegate {
    private weak var ble: BluetoothLowEnergy?
    private let deviceId: String

    init(ble: BluetoothLowEnergy, deviceId: String) {
        self.ble = ble
        self.deviceId = deviceId
        super.init()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            ble?.discoverServicesCallbacks[deviceId]?(error)
            ble?.discoverServicesCallbacks.removeValue(forKey: deviceId)
            return
        }

        // Discover characteristics for all services
        var pendingServices = peripheral.services?.count ?? 0
        if pendingServices == 0 {
            ble?.discoverServicesCallbacks[deviceId]?(nil)
            ble?.discoverServicesCallbacks.removeValue(forKey: deviceId)
            return
        }

        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // Discover descriptors for all characteristics
        for characteristic in service.characteristics ?? [] {
            peripheral.discoverDescriptors(for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        // Check if all services have been fully discovered
        var allDiscovered = true
        for service in peripheral.services ?? [] {
            if service.characteristics == nil {
                allDiscovered = false
                break
            }
            for char in service.characteristics ?? [] {
                if char.descriptors == nil {
                    allDiscovered = false
                    break
                }
            }
        }

        if allDiscovered {
            ble?.discoverServicesCallbacks[deviceId]?(nil)
            ble?.discoverServicesCallbacks.removeValue(forKey: deviceId)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let serviceUUID = characteristic.service?.uuid.uuidString ?? ""
        let characteristicUUID = characteristic.uuid.uuidString
        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"

        if let callback = ble?.readCharacteristicCallbacks[key] {
            if let error = error {
                callback(.failure(error))
            } else {
                let value = characteristic.value?.map { Int($0) } ?? []
                callback(.success(value))
            }
            ble?.readCharacteristicCallbacks.removeValue(forKey: key)
        } else {
            // This is a notification
            let value = characteristic.value?.map { Int($0) } ?? []
            ble?.plugin?.emitCharacteristicChanged(
                deviceId: deviceId,
                service: serviceUUID,
                characteristic: characteristicUUID,
                value: value
            )
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let serviceUUID = characteristic.service?.uuid.uuidString ?? ""
        let characteristicUUID = characteristic.uuid.uuidString
        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"

        ble?.writeCharacteristicCallbacks[key]?(error)
        ble?.writeCharacteristicCallbacks.removeValue(forKey: key)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let serviceUUID = characteristic.service?.uuid.uuidString ?? ""
        let characteristicUUID = characteristic.uuid.uuidString
        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)"

        ble?.notifyCallbacks[key]?(error)
        ble?.notifyCallbacks.removeValue(forKey: key)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: Error?) {
        let serviceUUID = descriptor.characteristic?.service?.uuid.uuidString ?? ""
        let characteristicUUID = descriptor.characteristic?.uuid.uuidString ?? ""
        let descriptorUUID = descriptor.uuid.uuidString
        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)-\(descriptorUUID)"

        if let callback = ble?.readDescriptorCallbacks[key] {
            if let error = error {
                callback(.failure(error))
            } else {
                var value: [Int] = []
                if let data = descriptor.value as? Data {
                    value = data.map { Int($0) }
                }
                callback(.success(value))
            }
            ble?.readDescriptorCallbacks.removeValue(forKey: key)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor descriptor: CBDescriptor, error: Error?) {
        let serviceUUID = descriptor.characteristic?.service?.uuid.uuidString ?? ""
        let characteristicUUID = descriptor.characteristic?.uuid.uuidString ?? ""
        let descriptorUUID = descriptor.uuid.uuidString
        let key = "\(deviceId)-\(serviceUUID)-\(characteristicUUID)-\(descriptorUUID)"

        ble?.writeDescriptorCallbacks[key]?(error)
        ble?.writeDescriptorCallbacks.removeValue(forKey: key)
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if let callback = ble?.readRssiCallbacks[deviceId] {
            if let error = error {
                callback(.failure(error))
            } else {
                callback(.success(RSSI.intValue))
            }
            ble?.readRssiCallbacks.removeValue(forKey: deviceId)
        }
    }
}
