package ee.forgr.plugin.bluetooth_low_energy;

import android.Manifest;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanFilter;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelUuid;
import android.provider.Settings;
import android.util.SparseArray;
import androidx.annotation.RequiresPermission;
import androidx.core.app.ActivityCompat;
import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;
import java.io.ByteArrayOutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

@CapacitorPlugin(
    name = "BluetoothLowEnergy",
    permissions = {
        @Permission(
            alias = "bluetooth",
            strings = {
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.BLUETOOTH_ADVERTISE
            }
        ),
        @Permission(
            alias = "legacyBluetooth",
            strings = {
                Manifest.permission.BLUETOOTH,
                Manifest.permission.BLUETOOTH_ADMIN
            }
        ),
        @Permission(
            alias = "location",
            strings = {
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION
            }
        )
    }
)
public class BluetoothLowEnergyPlugin extends Plugin {

    private final String pluginVersion = "9.0.2";
    private BluetoothManager bluetoothManager;
    private BluetoothAdapter bluetoothAdapter;
    private BluetoothLeScanner bluetoothLeScanner;
    private BluetoothLeAdvertiser bluetoothLeAdvertiser;
    private BluetoothGattServer gattServer;
    private final Map<String, BluetoothGattCharacteristic> localGattCharacteristics = new HashMap<>();
    private final Map<String, BluetoothGattService> localGattServices = new HashMap<>();
    private final Map<String, BluetoothDevice> connectedCentrals = new HashMap<>();

    private final Map<String, BluetoothDevice> discoveredDevices = new HashMap<>();
    private final Map<String, BluetoothGatt> connectedGatts = new HashMap<>();
    private final Map<String, List<BluetoothGattService>> deviceServices = new HashMap<>();

    private ScanCallback scanCallback;
    private AdvertiseCallback advertiseCallback;
    private Handler scanHandler;
    private Runnable scanTimeoutRunnable;
    private boolean isScanning = false;
    private String mode = "central";

    private String originalBluetoothAdapterName;
    private String advertisingBluetoothAdapterName;

    private PluginCall pendingConnectCall;
    private PluginCall pendingDiscoverCall;
    private PluginCall pendingReadCall;
    private PluginCall pendingWriteCall;
    private PluginCall pendingNotifyCall;
    private PluginCall pendingReadDescriptorCall;
    private PluginCall pendingWriteDescriptorCall;
    private PluginCall pendingRssiCall;
    private PluginCall pendingMtuCall;

    private static final UUID CLIENT_CHARACTERISTIC_CONFIG = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");

    private BroadcastReceiver bluetoothStateReceiver;
    private final Object peripheralStateLock = new Object();

    @Override
    public void load() {
        bluetoothManager = (BluetoothManager) getContext().getSystemService(Context.BLUETOOTH_SERVICE);
        if (bluetoothManager != null) {
            bluetoothAdapter = bluetoothManager.getAdapter();
        }
        scanHandler = new Handler(Looper.getMainLooper());
        bluetoothStateReceiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                if (!BluetoothAdapter.ACTION_STATE_CHANGED.equals(intent.getAction())) {
                    return;
                }
                int state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR);
                if (state == BluetoothAdapter.STATE_OFF) {
                    adapterStateChanged(false);
                } else if (state == BluetoothAdapter.STATE_ON) {
                    adapterStateChanged(true);
                }
            }
        };
        IntentFilter filter = new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED);
        getContext().registerReceiver(bluetoothStateReceiver, filter);
    }

    @Override
    protected void handleOnDestroy() {
        if (bluetoothStateReceiver != null) {
            try {
                getContext().unregisterReceiver(bluetoothStateReceiver);
            } catch (IllegalArgumentException e) {
                // Receiver was not registered
            }
            bluetoothStateReceiver = null;
        }
    }

    @PluginMethod
    public void initialize(PluginCall call) {
        mode = call.getString("mode", "central");

        if (bluetoothAdapter == null) {
            call.reject("Bluetooth is not available on this device");
            return;
        }

        if (mode.equals("central")) {
            bluetoothLeScanner = bluetoothAdapter.getBluetoothLeScanner();
        } else {
            bluetoothLeAdvertiser = bluetoothAdapter.getBluetoothLeAdvertiser();
        }

        call.resolve();
    }

    @PluginMethod
    public void isAvailable(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("available", bluetoothAdapter != null);
        call.resolve(ret);
    }

    @PluginMethod
    public void isEnabled(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("enabled", bluetoothAdapter != null && bluetoothAdapter.isEnabled());
        call.resolve(ret);
    }

    @PluginMethod
    public void isLocationEnabled(PluginCall call) {
        LocationManager locationManager = (LocationManager) getContext().getSystemService(Context.LOCATION_SERVICE);
        boolean enabled = false;
        if (locationManager != null) {
            enabled = locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                      locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER);
        }
        JSObject ret = new JSObject();
        ret.put("enabled", enabled);
        call.resolve(ret);
    }

    @PluginMethod
    public void openAppSettings(PluginCall call) {
        Intent intent = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS);
        intent.setData(android.net.Uri.parse("package:" + getContext().getPackageName()));
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        getContext().startActivity(intent);
        call.resolve();
    }

    @PluginMethod
    public void openBluetoothSettings(PluginCall call) {
        Intent intent = new Intent(Settings.ACTION_BLUETOOTH_SETTINGS);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        getContext().startActivity(intent);
        call.resolve();
    }

    @PluginMethod
    public void openLocationSettings(PluginCall call) {
        Intent intent = new Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        getContext().startActivity(intent);
        call.resolve();
    }

    @PluginMethod
    public void checkPermissions(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("bluetooth", getBluetoothPermissionState());
        ret.put("location", getLocationPermissionState());
        call.resolve(ret);
    }

    @PluginMethod
    public void requestPermissions(PluginCall call) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            requestPermissionForAlias("bluetooth", call, "permissionCallback");
        } else {
            requestPermissionForAlias("location", call, "permissionCallback");
        }
    }

    @PermissionCallback
    private void permissionCallback(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("bluetooth", getBluetoothPermissionState());
        ret.put("location", getLocationPermissionState());
        call.resolve(ret);
    }

    private String getBluetoothPermissionState() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
                ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED) {
                return "granted";
            }
            return "prompt";
        }
        return "granted";
    }

    private String getLocationPermissionState() {
        if (ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            return "granted";
        }
        return "prompt";
    }

    @PluginMethod
    public void startScan(PluginCall call) {
        if (bluetoothLeScanner == null) {
            call.reject("Bluetooth scanner not available");
            return;
        }

        if (!hasBlePermissions()) {
            call.reject("Required permissions not granted");
            return;
        }

        JSArray servicesArray = call.getArray("services");
        double timeout = call.getDouble("timeout", 0.0);
        boolean allowDuplicates = call.getBoolean("allowDuplicates", false);

        List<ScanFilter> filters = new ArrayList<>();
        if (servicesArray != null) {
            try {
                for (int i = 0; i < servicesArray.length(); i++) {
                    String serviceUuid = servicesArray.getString(i);
                    ScanFilter filter = new ScanFilter.Builder()
                        .setServiceUuid(ParcelUuid.fromString(normalizeUuid(serviceUuid)))
                        .build();
                    filters.add(filter);
                }
            } catch (Exception e) {
                // Ignore filter errors
            }
        }

        ScanSettings.Builder settingsBuilder = new ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY);

        if (!allowDuplicates) {
            settingsBuilder.setCallbackType(ScanSettings.CALLBACK_TYPE_FIRST_MATCH);
        }

        scanCallback = new ScanCallback() {
            @Override
            public void onScanResult(int callbackType, ScanResult result) {
                handleScanResult(result);
            }

            @Override
            public void onBatchScanResults(List<ScanResult> results) {
                for (ScanResult result : results) {
                    handleScanResult(result);
                }
            }

            @Override
            public void onScanFailed(int errorCode) {
                // Scan failed
            }
        };

        try {
            if (filters.isEmpty()) {
                bluetoothLeScanner.startScan(scanCallback);
            } else {
                bluetoothLeScanner.startScan(filters, settingsBuilder.build(), scanCallback);
            }
            isScanning = true;

            cancelScanTimeout();
            if (timeout > 0) {
                scanTimeoutRunnable = this::stopScanInternal;
                scanHandler.postDelayed(scanTimeoutRunnable, (long) timeout);
            }

            call.resolve();
        } catch (SecurityException e) {
            cleanupScanStartFailure();
            call.reject("Permission denied: " + e.getMessage());
        } catch (IllegalStateException e) {
            cleanupScanStartFailure();
            call.reject("Bluetooth is off: " + e.getMessage());
        }
    }

    private void handleScanResult(ScanResult result) {
        BluetoothDevice device = result.getDevice();
        String deviceId = device.getAddress();
        discoveredDevices.put(deviceId, device);

        JSObject deviceObj = new JSObject();
        deviceObj.put("deviceId", deviceId);
        String name = null;
        if (result.getScanRecord() != null) {
            name = result.getScanRecord().getDeviceName();
        }
        if (name != null) {
            deviceObj.put("name", name);
        } else {
            try {
                deviceObj.put("name", device.getName());
            } catch (SecurityException e) {
                deviceObj.put("name", null);
            }
        }
        deviceObj.put("rssi", result.getRssi());

        if (result.getScanRecord() != null) {
            SparseArray<byte[]> manufacturerDataArray = result.getScanRecord().getManufacturerSpecificData();
            if (manufacturerDataArray != null && manufacturerDataArray.size() > 0) {
                ByteArrayOutputStream output = new ByteArrayOutputStream();
                for (int i = 0; i < manufacturerDataArray.size(); i++) {
                    int companyId = manufacturerDataArray.keyAt(i);
                    byte[] data = manufacturerDataArray.valueAt(i);

                    // Append company ID in little-endian order followed by payload to match iOS format.
                    output.write(companyId & 0xFF);
                    output.write((companyId >> 8) & 0xFF);
                    if (data != null) {
                        output.write(data, 0, data.length);
                    }
                }

                deviceObj.put("manufacturerData", bytesToHex(output.toByteArray()));
            }

            List<ParcelUuid> serviceUuids = result.getScanRecord().getServiceUuids();
            if (serviceUuids != null) {
                JSArray uuids = new JSArray();
                for (ParcelUuid uuid : serviceUuids) {
                    uuids.put(uuid.getUuid().toString());
                }
                deviceObj.put("serviceUuids", uuids);
            }
        }

        JSObject event = new JSObject();
        event.put("device", deviceObj);
        notifyListeners("deviceScanned", event);
    }

    @PluginMethod
    public void stopScan(PluginCall call) {
        stopScanInternal();
        call.resolve();
    }

    private void stopScanInternal() {
        if (bluetoothLeScanner != null && scanCallback != null && isScanning) {
            try {
                bluetoothLeScanner.stopScan(scanCallback);
            } catch (SecurityException e) {
                // Ignore
            } catch (IllegalStateException e) {
                // Ignore when adapter is off; nothing left to stop
            }
        }
        cancelScanTimeout();
        isScanning = false;
        scanCallback = null;
    }

    private void cleanupScanStartFailure() {
        cancelScanTimeout();
        scanCallback = null;
        isScanning = false;
    }

    private void cancelScanTimeout() {
        if (scanTimeoutRunnable != null) {
            scanHandler.removeCallbacks(scanTimeoutRunnable);
            scanTimeoutRunnable = null;
        }
    }

    @PluginMethod
    public void connect(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothDevice device = discoveredDevices.get(deviceId);
        if (device == null) {
            // Try to get device by address
            if (bluetoothAdapter != null) {
                try {
                    device = bluetoothAdapter.getRemoteDevice(deviceId);
                } catch (Exception e) {
                    call.reject("Device not found");
                    return;
                }
            } else {
                call.reject("Device not found");
                return;
            }
        }

        boolean autoConnect = call.getBoolean("autoConnect", false);
        pendingConnectCall = call;

        try {
            BluetoothGatt gatt = connectGatt(device, autoConnect);
            connectedGatts.put(deviceId, gatt);
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void disconnect(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt != null) {
            try {
                gatt.disconnect();
                gatt.close();
            } catch (SecurityException e) {
                // Ignore
            }
            connectedGatts.remove(deviceId);
            deviceServices.remove(deviceId);
        }

        JSObject event = new JSObject();
        event.put("deviceId", deviceId);
        notifyListeners("deviceDisconnected", event);

        call.resolve();
    }

    @PluginMethod
    public void createBond(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothDevice device = discoveredDevices.get(deviceId);
        if (device == null) {
            call.reject("Device not found");
            return;
        }

        try {
            device.createBond();
            call.resolve();
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void isBonded(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothDevice device = discoveredDevices.get(deviceId);
        if (device == null) {
            JSObject ret = new JSObject();
            ret.put("bonded", false);
            call.resolve(ret);
            return;
        }

        try {
            boolean bonded = device.getBondState() == BluetoothDevice.BOND_BONDED;
            JSObject ret = new JSObject();
            ret.put("bonded", bonded);
            call.resolve(ret);
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void discoverServices(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        pendingDiscoverCall = call;
        try {
            gatt.discoverServices();
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void getServices(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        List<BluetoothGattService> services = gatt.getServices();
        JSArray servicesArray = new JSArray();

        for (BluetoothGattService service : services) {
            JSObject serviceObj = new JSObject();
            serviceObj.put("uuid", service.getUuid().toString());

            JSArray characteristicsArray = new JSArray();
            for (BluetoothGattCharacteristic characteristic : service.getCharacteristics()) {
                JSObject charObj = new JSObject();
                charObj.put("uuid", characteristic.getUuid().toString());

                JSObject properties = new JSObject();
                int props = characteristic.getProperties();
                properties.put("broadcast", (props & BluetoothGattCharacteristic.PROPERTY_BROADCAST) != 0);
                properties.put("read", (props & BluetoothGattCharacteristic.PROPERTY_READ) != 0);
                properties.put("writeWithoutResponse", (props & BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0);
                properties.put("write", (props & BluetoothGattCharacteristic.PROPERTY_WRITE) != 0);
                properties.put("notify", (props & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0);
                properties.put("indicate", (props & BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0);
                properties.put("authenticatedSignedWrites", (props & BluetoothGattCharacteristic.PROPERTY_SIGNED_WRITE) != 0);
                properties.put("extendedProperties", (props & BluetoothGattCharacteristic.PROPERTY_EXTENDED_PROPS) != 0);
                charObj.put("properties", properties);

                JSArray descriptorsArray = new JSArray();
                for (BluetoothGattDescriptor descriptor : characteristic.getDescriptors()) {
                    JSObject descObj = new JSObject();
                    descObj.put("uuid", descriptor.getUuid().toString());
                    descriptorsArray.put(descObj);
                }
                charObj.put("descriptors", descriptorsArray);

                characteristicsArray.put(charObj);
            }
            serviceObj.put("characteristics", characteristicsArray);

            servicesArray.put(serviceObj);
        }

        JSObject ret = new JSObject();
        ret.put("services", servicesArray);
        call.resolve(ret);
    }

    @PluginMethod
    public void getConnectedDevices(PluginCall call) {
        JSArray devicesArray = new JSArray();
        for (Map.Entry<String, BluetoothGatt> entry : connectedGatts.entrySet()) {
            JSObject deviceObj = new JSObject();
            deviceObj.put("deviceId", entry.getKey());
            try {
                BluetoothDevice device = entry.getValue().getDevice();
                deviceObj.put("name", device.getName());
            } catch (SecurityException e) {
                deviceObj.put("name", null);
            }
            devicesArray.put(deviceObj);
        }

        JSObject ret = new JSObject();
        ret.put("devices", devicesArray);
        call.resolve(ret);
    }

    @PluginMethod
    public void readCharacteristic(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null) {
            call.reject("deviceId, service, and characteristic are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattCharacteristic characteristic = findCharacteristic(gatt, serviceUuid, characteristicUuid);
        if (characteristic == null) {
            call.reject("Characteristic not found");
            return;
        }

        pendingReadCall = call;
        try {
            gatt.readCharacteristic(characteristic);
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void writeCharacteristic(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");
        JSArray valueArray = call.getArray("value");
        String writeType = call.getString("type", "withResponse");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null || valueArray == null) {
            call.reject("deviceId, service, characteristic, and value are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattCharacteristic characteristic = findCharacteristic(gatt, serviceUuid, characteristicUuid);
        if (characteristic == null) {
            call.reject("Characteristic not found");
            return;
        }

        try {
            byte[] value = jsArrayToBytes(valueArray);
            int gattWriteType = writeType.equals("withoutResponse")
                ? BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                : BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT;

            pendingWriteCall = call;
            writeValue(gatt, characteristic, value, gattWriteType);
        } catch (Exception e) {
            call.reject("Failed to write: " + e.getMessage());
        }
    }

    @PluginMethod
    public void startCharacteristicNotifications(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null) {
            call.reject("deviceId, service, and characteristic are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattCharacteristic characteristic = findCharacteristic(gatt, serviceUuid, characteristicUuid);
        if (characteristic == null) {
            call.reject("Characteristic not found");
            return;
        }

        try {
            gatt.setCharacteristicNotification(characteristic, true);

            BluetoothGattDescriptor descriptor = characteristic.getDescriptor(CLIENT_CHARACTERISTIC_CONFIG);
            if (descriptor != null) {
                int properties = characteristic.getProperties();
                byte[] value = (properties & BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0
                    ? BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
                    : BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE;
                pendingNotifyCall = call;
                writeValue(gatt, descriptor, value);
            } else {
                call.resolve();
            }
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void stopCharacteristicNotifications(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null) {
            call.reject("deviceId, service, and characteristic are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattCharacteristic characteristic = findCharacteristic(gatt, serviceUuid, characteristicUuid);
        if (characteristic == null) {
            call.reject("Characteristic not found");
            return;
        }

        try {
            gatt.setCharacteristicNotification(characteristic, false);

            BluetoothGattDescriptor descriptor = characteristic.getDescriptor(CLIENT_CHARACTERISTIC_CONFIG);
            if (descriptor != null) {
                pendingNotifyCall = call;
                writeValue(gatt, descriptor, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE);
            } else {
                call.resolve();
            }
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void readDescriptor(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");
        String descriptorUuid = call.getString("descriptor");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null || descriptorUuid == null) {
            call.reject("deviceId, service, characteristic, and descriptor are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattDescriptor descriptor = findDescriptor(gatt, serviceUuid, characteristicUuid, descriptorUuid);
        if (descriptor == null) {
            call.reject("Descriptor not found");
            return;
        }

        pendingReadDescriptorCall = call;
        try {
            gatt.readDescriptor(descriptor);
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void writeDescriptor(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");
        String descriptorUuid = call.getString("descriptor");
        JSArray valueArray = call.getArray("value");

        if (deviceId == null || serviceUuid == null || characteristicUuid == null || descriptorUuid == null || valueArray == null) {
            call.reject("deviceId, service, characteristic, descriptor, and value are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        BluetoothGattDescriptor descriptor = findDescriptor(gatt, serviceUuid, characteristicUuid, descriptorUuid);
        if (descriptor == null) {
            call.reject("Descriptor not found");
            return;
        }

        try {
            byte[] value = jsArrayToBytes(valueArray);
            pendingWriteDescriptorCall = call;
            writeValue(gatt, descriptor, value);
        } catch (Exception e) {
            call.reject("Failed to write: " + e.getMessage());
        }
    }

    @PluginMethod
    public void readRssi(PluginCall call) {
        String deviceId = call.getString("deviceId");
        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        pendingRssiCall = call;
        try {
            gatt.readRemoteRssi();
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void requestMtu(PluginCall call) {
        String deviceId = call.getString("deviceId");
        Integer mtu = call.getInt("mtu");

        if (deviceId == null || mtu == null) {
            call.reject("deviceId and mtu are required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        pendingMtuCall = call;
        try {
            gatt.requestMtu(mtu);
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void requestConnectionPriority(PluginCall call) {
        String deviceId = call.getString("deviceId");
        String priority = call.getString("priority", "balanced");

        if (deviceId == null) {
            call.reject("deviceId is required");
            return;
        }

        BluetoothGatt gatt = connectedGatts.get(deviceId);
        if (gatt == null) {
            call.reject("Device not connected");
            return;
        }

        int priorityValue;
        switch (priority) {
            case "high":
                priorityValue = BluetoothGatt.CONNECTION_PRIORITY_HIGH;
                break;
            case "low":
                priorityValue = BluetoothGatt.CONNECTION_PRIORITY_LOW_POWER;
                break;
            default:
                priorityValue = BluetoothGatt.CONNECTION_PRIORITY_BALANCED;
                break;
        }

        try {
            gatt.requestConnectionPriority(priorityValue);
            call.resolve();
        } catch (SecurityException e) {
            call.reject("Permission denied: " + e.getMessage());
        }
    }

    @PluginMethod
    public void startAdvertising(PluginCall call) {
        if (bluetoothLeAdvertiser == null) {
            call.reject("Bluetooth advertiser not available");
            return;
        }

        String name = call.getString("name");
        if (name != null && name.trim().isEmpty()) {
            name = null;
        }
        boolean includeName = call.getBoolean("includeName", true);
        boolean includeTxPowerLevel = call.getBoolean("includeTxPowerLevel", false);
        JSArray servicesArray = call.getArray("services");

        AdvertiseSettings settings = new AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setConnectable(true)
            .setTimeout(0)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .build();

        if (includeName && name != null) {
            if (!setBluetoothAdapterNameForAdvertising(name, call)) {
                return;
            }
        }

        AdvertiseData.Builder dataBuilder = new AdvertiseData.Builder()
            .setIncludeDeviceName(includeName)
            .setIncludeTxPowerLevel(includeTxPowerLevel);

        if (servicesArray != null) {
            try {
                for (int i = 0; i < servicesArray.length(); i++) {
                    String serviceUuid = servicesArray.getString(i);
                    dataBuilder.addServiceUuid(ParcelUuid.fromString(normalizeUuid(serviceUuid)));
                }
            } catch (Exception e) {
                // Ignore
            }
        }

        AdvertiseCallback callback = new AdvertiseCallback() {
            @Override
            public void onStartSuccess(AdvertiseSettings settingsInEffect) {
                // Advertising started
            }

            @Override
            public void onStartFailure(int errorCode) {
                // Advertising failed
                restoreBluetoothAdapterNameIfNeeded();
            }
        };

        String rejectMessage = null;
        synchronized (peripheralStateLock) {
            advertiseCallback = callback;
            try {
                bluetoothLeAdvertiser.startAdvertising(settings, dataBuilder.build(), advertiseCallback);
            } catch (SecurityException e) {
                advertiseCallback = null;
                rejectMessage = "Permission denied: " + e.getMessage();
            } catch (IllegalStateException e) {
                advertiseCallback = null;
                rejectMessage = "Bluetooth is off: " + e.getMessage();
            }
        }
        if (rejectMessage != null) {
            restoreBluetoothAdapterNameIfNeeded();
            call.reject(rejectMessage);
        } else {
            call.resolve();
        }
    }

    @PluginMethod
    public void stopAdvertising(PluginCall call) {
        synchronized (peripheralStateLock) {
            if (bluetoothLeAdvertiser != null && advertiseCallback != null) {
                try {
                    bluetoothLeAdvertiser.stopAdvertising(advertiseCallback);
                } catch (SecurityException e) {
                    // Ignore
                } catch (IllegalStateException e) {
                    // Ignore when adapter is off
                }
                advertiseCallback = null;
            }
        }
        restoreBluetoothAdapterNameIfNeeded();
        call.resolve();
    }


    @PluginMethod
    public void addGattService(PluginCall call) {
        if (!"peripheral".equals(mode)) {
            call.reject("GATT server is only available in peripheral mode");
            return;
        }

        String serviceUuid = call.getString("service");
        if (serviceUuid == null) {
            call.reject("Service UUID is required");
            return;
        }

        JSArray characteristicsArray = call.getArray("characteristics");
        if (characteristicsArray == null) {
            call.reject("Characteristics array is required");
            return;
        }

        String rejectMessage = null;
        try {
            synchronized (peripheralStateLock) {
                ensureGattServer();
                if (gattServer == null) {
                    rejectMessage = "Failed to open GATT server";
                } else {
                    String normalizedServiceUuid = normalizeUuid(serviceUuid);
                    if (localGattServices.containsKey(normalizedServiceUuid)) {
                        rejectMessage = "Service already exists";
                    } else {
                        BluetoothGattService service = new BluetoothGattService(
                            UUID.fromString(normalizedServiceUuid),
                            BluetoothGattService.SERVICE_TYPE_PRIMARY
                        );

                        for (int i = 0; i < characteristicsArray.length() && rejectMessage == null; i++) {
                            JSObject characteristicObj = JSObject.fromJSONObject(characteristicsArray.getJSONObject(i));
                            if (characteristicObj == null) {
                                continue;
                            }

                            String characteristicUuid = characteristicObj.getString("uuid");
                            if (characteristicUuid == null) {
                                rejectMessage = "Characteristic UUID is required";
                                break;
                            }

                            JSObject propertiesObj = characteristicObj.getJSObject("properties");
                            int properties = parseCharacteristicProperties(propertiesObj);
                            int permissions = parseCharacteristicPermissions(propertiesObj);

                            BluetoothGattCharacteristic characteristic = new BluetoothGattCharacteristic(
                                UUID.fromString(normalizeUuid(characteristicUuid)),
                                properties,
                                permissions
                            );

                            JSArray valueArray = characteristicObj.has("value") ? JSArray.from(characteristicObj.getJSONArray("value")) : null;
                            if (valueArray != null) {
                                characteristic.setValue(jsArrayToBytes(valueArray));
                            }

                            if (propertiesObj != null && (propertiesObj.getBoolean("notify", false) || propertiesObj.getBoolean("indicate", false))) {
                                BluetoothGattDescriptor ccc = new BluetoothGattDescriptor(
                                    CLIENT_CHARACTERISTIC_CONFIG,
                                    BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE
                                );
                                characteristic.addDescriptor(ccc);
                            }

                            JSArray descriptorsArray = characteristicObj.has("descriptors") ? JSArray.from(characteristicObj.getJSONArray("descriptors")) : null;
                            if (descriptorsArray != null) {
                                for (int j = 0; j < descriptorsArray.length(); j++) {
                                    JSObject descriptorObj = JSObject.fromJSONObject(descriptorsArray.getJSONObject(j));
                                    if (descriptorObj == null) {
                                        continue;
                                    }
                                    String descriptorUuid = descriptorObj.getString("uuid");
                                    if (descriptorUuid == null) {
                                        continue;
                                    }
                                    BluetoothGattDescriptor descriptor = new BluetoothGattDescriptor(
                                        UUID.fromString(normalizeUuid(descriptorUuid)),
                                        BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE
                                    );
                                    JSArray descriptorValue = descriptorObj.has("value") ? JSArray.from(descriptorObj.getJSONArray("value")) : null;
                                    if (descriptorValue != null) {
                                        descriptor.setValue(jsArrayToBytes(descriptorValue));
                                    }
                                    characteristic.addDescriptor(descriptor);
                                }
                            }

                            service.addCharacteristic(characteristic);
                            localGattCharacteristics.put(normalizedServiceUuid + "/" + normalizeUuid(characteristicUuid), characteristic);
                        }

                        if (rejectMessage == null) {
                            boolean added = gattServer.addService(service);
                            if (!added) {
                                rejectMessage = "Failed to add GATT service";
                            } else {
                                localGattServices.put(normalizedServiceUuid, service);
                            }
                        }
                    }
                }
            }
        } catch (Exception e) {
            rejectMessage = "Failed to add GATT service: " + e.getMessage();
        }
        if (rejectMessage != null) {
            call.reject(rejectMessage);
        } else {
            call.resolve();
        }
    }

    @PluginMethod
    public void removeGattService(PluginCall call) {
        String serviceUuid = call.getString("service");
        if (serviceUuid == null) {
            call.reject("Service UUID is required");
            return;
        }

        String rejectMessage = null;
        synchronized (peripheralStateLock) {
            if (gattServer == null) {
                rejectMessage = "GATT server is not initialized";
            } else {
                String normalizedServiceUuid = normalizeUuid(serviceUuid);
                BluetoothGattService service = localGattServices.remove(normalizedServiceUuid);
                if (service == null) {
                    rejectMessage = "Service not found";
                } else {
                    localGattCharacteristics.entrySet().removeIf(entry -> entry.getKey().startsWith(normalizedServiceUuid + "/"));
                    gattServer.removeService(service);
                }
            }
        }
        if (rejectMessage != null) {
            call.reject(rejectMessage);
        } else {
            call.resolve();
        }
    }

    @PluginMethod
    public void setGattCharacteristicValue(PluginCall call) {
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");
        JSArray valueArray = call.getArray("value");

        if (serviceUuid == null || characteristicUuid == null || valueArray == null) {
            call.reject("Service, characteristic, and value are required");
            return;
        }

        String rejectMessage = null;
        try {
            synchronized (peripheralStateLock) {
                BluetoothGattCharacteristic characteristic = localGattCharacteristics.get(
                    normalizeUuid(serviceUuid) + "/" + normalizeUuid(characteristicUuid)
                );
                if (characteristic == null) {
                    rejectMessage = "Characteristic not found";
                } else {
                    characteristic.setValue(jsArrayToBytes(valueArray));
                }
            }
        } catch (Exception e) {
            call.reject("Failed to set characteristic value: " + e.getMessage());
            return;
        }
        if (rejectMessage != null) {
            call.reject(rejectMessage);
        } else {
            call.resolve();
        }
    }

    @PluginMethod
    public void notifyGattCharacteristicChanged(PluginCall call) {
        String serviceUuid = call.getString("service");
        String characteristicUuid = call.getString("characteristic");
        String deviceId = call.getString("deviceId");
        JSArray valueArray = call.getArray("value");

        if (serviceUuid == null || characteristicUuid == null || valueArray == null) {
            call.reject("Service, characteristic, and value are required");
            return;
        }

        String rejectMessage = null;
        try {
            synchronized (peripheralStateLock) {
                if (gattServer == null) {
                    rejectMessage = "GATT server is not initialized";
                } else {
                    BluetoothGattCharacteristic characteristic = localGattCharacteristics.get(
                        normalizeUuid(serviceUuid) + "/" + normalizeUuid(characteristicUuid)
                    );
                    if (characteristic == null) {
                        rejectMessage = "Characteristic not found";
                    } else {
                        characteristic.setValue(jsArrayToBytes(valueArray));
                        boolean indicate = (characteristic.getProperties() & BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0;
                        if (deviceId != null) {
                            BluetoothDevice device = connectedCentrals.get(deviceId);
                            if (device == null) {
                                rejectMessage = "Central not connected";
                            } else {
                                gattServer.notifyCharacteristicChanged(device, characteristic, indicate);
                            }
                        } else {
                            for (BluetoothDevice device : new ArrayList<>(connectedCentrals.values())) {
                                gattServer.notifyCharacteristicChanged(device, characteristic, indicate);
                            }
                        }
                    }
                }
            }
        } catch (Exception e) {
            call.reject("Failed to notify characteristic change: " + e.getMessage());
            return;
        }
        if (rejectMessage != null) {
            call.reject(rejectMessage);
        } else {
            call.resolve();
        }
    }

    @PluginMethod
    public void startForegroundService(PluginCall call) {
        // Foreground service implementation would go here
        // This requires additional setup with a ForegroundService class
        call.resolve();
    }

    @PluginMethod
    public void stopForegroundService(PluginCall call) {
        call.resolve();
    }

    @PluginMethod
    public void getPluginVersion(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("version", pluginVersion);
        call.resolve(ret);
    }

    // MARK: - GATT Callback

    private final BluetoothGattCallback gattCallback = new BluetoothGattCallback() {
        @Override
        public void onConnectionStateChange(BluetoothGatt gatt, int status, int newState) {
            String deviceId = gatt.getDevice().getAddress();

            if (newState == BluetoothProfile.STATE_CONNECTED) {
                if (pendingConnectCall != null) {
                    pendingConnectCall.resolve();
                    pendingConnectCall = null;
                }

                JSObject event = new JSObject();
                event.put("deviceId", deviceId);
                notifyListeners("deviceConnected", event);
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                connectedGatts.remove(deviceId);
                deviceServices.remove(deviceId);

                JSObject event = new JSObject();
                event.put("deviceId", deviceId);
                notifyListeners("deviceDisconnected", event);
            }
        }

        @Override
        public void onServicesDiscovered(BluetoothGatt gatt, int status) {
            if (pendingDiscoverCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    pendingDiscoverCall.resolve();
                } else {
                    pendingDiscoverCall.reject("Service discovery failed");
                }
                pendingDiscoverCall = null;
            }
        }

        // Android 12 and older: the value is in the object shared with outgoing writes, see connectGatt
        @Override
        public void onCharacteristicRead(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, int status) {
            onCharacteristicRead(gatt, characteristic, characteristic.getValue(), status);
        }

        @Override
        public void onCharacteristicRead(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, byte[] value, int status) {
            if (pendingReadCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    JSObject ret = new JSObject();
                    ret.put("value", bytesToJsArray(value));
                    pendingReadCall.resolve(ret);
                } else {
                    pendingReadCall.reject("Read failed");
                }
                pendingReadCall = null;
            }
        }

        @Override
        public void onCharacteristicWrite(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, int status) {
            if (pendingWriteCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    pendingWriteCall.resolve();
                } else {
                    pendingWriteCall.reject("Write failed");
                }
                pendingWriteCall = null;
            }
        }

        @Override
        public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic) {
            onCharacteristicChanged(gatt, characteristic, characteristic.getValue());
        }

        @Override
        public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, byte[] value) {
            String deviceId = gatt.getDevice().getAddress();
            String serviceUuid = characteristic.getService().getUuid().toString();
            String characteristicUuid = characteristic.getUuid().toString();

            JSObject event = new JSObject();
            event.put("deviceId", deviceId);
            event.put("service", serviceUuid);
            event.put("characteristic", characteristicUuid);
            event.put("value", bytesToJsArray(value));
            notifyListeners("characteristicChanged", event);
        }

        @Override
        public void onDescriptorRead(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, int status) {
            onDescriptorRead(gatt, descriptor, status, descriptor.getValue());
        }

        @Override
        public void onDescriptorRead(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, int status, byte[] value) {
            if (pendingReadDescriptorCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    JSObject ret = new JSObject();
                    ret.put("value", bytesToJsArray(value));
                    pendingReadDescriptorCall.resolve(ret);
                } else {
                    pendingReadDescriptorCall.reject("Read failed");
                }
                pendingReadDescriptorCall = null;
            }
        }

        @Override
        public void onDescriptorWrite(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, int status) {
            if (pendingNotifyCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    pendingNotifyCall.resolve();
                } else {
                    pendingNotifyCall.reject("Failed to enable notifications");
                }
                pendingNotifyCall = null;
            } else if (pendingWriteDescriptorCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    pendingWriteDescriptorCall.resolve();
                } else {
                    pendingWriteDescriptorCall.reject("Write failed");
                }
                pendingWriteDescriptorCall = null;
            }
        }

        @Override
        public void onReadRemoteRssi(BluetoothGatt gatt, int rssi, int status) {
            if (pendingRssiCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    JSObject ret = new JSObject();
                    ret.put("rssi", rssi);
                    pendingRssiCall.resolve(ret);
                } else {
                    pendingRssiCall.reject("Failed to read RSSI");
                }
                pendingRssiCall = null;
            }
        }

        @Override
        public void onMtuChanged(BluetoothGatt gatt, int mtu, int status) {
            if (pendingMtuCall != null) {
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    JSObject ret = new JSObject();
                    ret.put("mtu", mtu);
                    pendingMtuCall.resolve(ret);
                } else {
                    pendingMtuCall.reject("Failed to change MTU");
                }
                pendingMtuCall = null;
            }
        }
    };

    // MARK: - Helper Methods

    /**
     * Before Android 13 a characteristic keeps one value for both directions, so a write and a
     * notification must not meet. Plugin calls run on one thread: callbacks delivered on that thread
     * cannot interrupt a write. Android 8.0 stores the incoming value before switching threads, so a
     * handler does not help there.
     */
    private BluetoothGatt connectGatt(BluetoothDevice device, boolean autoConnect) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1 && Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return device.connectGatt(
                getContext(),
                autoConnect,
                gattCallback,
                BluetoothDevice.TRANSPORT_AUTO,
                BluetoothDevice.PHY_LE_1M_MASK,
                new Handler(Looper.myLooper())
            );
        }
        return device.connectGatt(getContext(), autoConnect, gattCallback);
    }

    /** Android 13 passes the value along. Before that it is stored in the characteristic. */
    private static boolean writeValue(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, byte[] value, int writeType) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return gatt.writeCharacteristic(characteristic, value, writeType) == BluetoothStatusCodes.SUCCESS;
        }
        characteristic.setWriteType(writeType);
        characteristic.setValue(value);
        return gatt.writeCharacteristic(characteristic);
    }

    private static boolean writeValue(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, byte[] value) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS;
        }
        descriptor.setValue(value);
        return gatt.writeDescriptor(descriptor);
    }

    private boolean hasBlePermissions() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
                   ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED;
        } else {
            return ActivityCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED;
        }
    }

    private boolean setBluetoothAdapterNameForAdvertising(String name, PluginCall call) {
        if (bluetoothAdapter == null) {
            call.reject("Bluetooth adapter not available");
            return false;
        }

        try {
            if (originalBluetoothAdapterName == null) {
                originalBluetoothAdapterName = bluetoothAdapter.getName();
            }
            advertisingBluetoothAdapterName = name;

            boolean updated = bluetoothAdapter.setName(name);
            if (!updated) {
                restoreBluetoothAdapterNameIfNeeded();
                call.reject("Failed to set Bluetooth adapter name for advertising");
                return false;
            }

            return true;
        } catch (SecurityException e) {
            restoreBluetoothAdapterNameIfNeeded();
            call.reject("Permission denied: " + e.getMessage());
            return false;
        }
    }

    private void restoreBluetoothAdapterNameIfNeeded() {
        if (bluetoothAdapter == null || originalBluetoothAdapterName == null) {
            advertisingBluetoothAdapterName = null;
            originalBluetoothAdapterName = null;
            return;
        }

        try {
            String currentName = bluetoothAdapter.getName();
            if (advertisingBluetoothAdapterName != null && advertisingBluetoothAdapterName.equals(currentName)) {
                bluetoothAdapter.setName(originalBluetoothAdapterName);
            }
        } catch (SecurityException e) {
            // Ignore
        } finally {
            advertisingBluetoothAdapterName = null;
            originalBluetoothAdapterName = null;
        }
    }

    private BluetoothGattCharacteristic findCharacteristic(BluetoothGatt gatt, String serviceUuid, String characteristicUuid) {
        BluetoothGattService service = gatt.getService(UUID.fromString(normalizeUuid(serviceUuid)));
        if (service == null) {
            return null;
        }
        return service.getCharacteristic(UUID.fromString(normalizeUuid(characteristicUuid)));
    }

    private BluetoothGattDescriptor findDescriptor(BluetoothGatt gatt, String serviceUuid, String characteristicUuid, String descriptorUuid) {
        BluetoothGattCharacteristic characteristic = findCharacteristic(gatt, serviceUuid, characteristicUuid);
        if (characteristic == null) {
            return null;
        }
        return characteristic.getDescriptor(UUID.fromString(normalizeUuid(descriptorUuid)));
    }

    private String normalizeUuid(String uuid) {
        if (uuid.length() == 4) {
            return "0000" + uuid.toLowerCase() + "-0000-1000-8000-00805f9b34fb";
        } else if (uuid.length() == 8) {
            return uuid.toLowerCase() + "-0000-1000-8000-00805f9b34fb";
        }
        return uuid.toLowerCase();
    }

    private String bytesToHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder();
        for (byte b : bytes) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }

    private byte[] jsArrayToBytes(JSArray array) throws Exception {
        byte[] bytes = new byte[array.length()];
        for (int i = 0; i < array.length(); i++) {
            bytes[i] = (byte) array.getInt(i);
        }
        return bytes;
    }


    private void ensureGattServer() {
        synchronized (peripheralStateLock) {
            if (gattServer == null && bluetoothManager != null) {
                try {
                    gattServer = bluetoothManager.openGattServer(getContext(), gattServerCallback);
                } catch (SecurityException e) {
                    // Ignore
                } catch (IllegalStateException e) {
                    // Ignore when adapter is off
                }
            }
        }
    }

    private void adapterStateChanged(boolean enabled) {
        List<String> disconnectedCentralIds = new ArrayList<>();
        synchronized (peripheralStateLock) {
            if (!enabled) {
                if (gattServer != null) {
                    try {
                        gattServer.close();
                    } catch (SecurityException e) {
                        // Ignore
                    }
                    gattServer = null;
                }
                localGattServices.clear();
                localGattCharacteristics.clear();
                advertiseCallback = null;
                disconnectedCentralIds.addAll(connectedCentrals.keySet());
                connectedCentrals.clear();
            } else if (bluetoothAdapter != null) {
                if ("central".equals(mode) && bluetoothLeScanner == null) {
                    bluetoothLeScanner = bluetoothAdapter.getBluetoothLeScanner();
                } else if ("peripheral".equals(mode) && bluetoothLeAdvertiser == null) {
                    bluetoothLeAdvertiser = bluetoothAdapter.getBluetoothLeAdvertiser();
                }
            }
        }

        for (String deviceId : disconnectedCentralIds) {
            JSObject centralEvent = new JSObject();
            centralEvent.put("deviceId", deviceId);
            notifyListeners("centralDisconnected", centralEvent);
        }

        JSObject event = new JSObject();
        event.put("enabled", enabled);
        notifyListeners("adapterStateChanged", event);
    }

    private int parseCharacteristicProperties(JSObject propertiesObj) {
        int properties = 0;
        if (propertiesObj == null) {
            return properties;
        }
        if (propertiesObj.getBoolean("broadcast", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_BROADCAST;
        }
        if (propertiesObj.getBoolean("read", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_READ;
        }
        if (propertiesObj.getBoolean("writeWithoutResponse", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE;
        }
        if (propertiesObj.getBoolean("write", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_WRITE;
        }
        if (propertiesObj.getBoolean("notify", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_NOTIFY;
        }
        if (propertiesObj.getBoolean("indicate", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_INDICATE;
        }
        if (propertiesObj.getBoolean("authenticatedSignedWrites", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_SIGNED_WRITE;
        }
        if (propertiesObj.getBoolean("extendedProperties", false)) {
            properties |= BluetoothGattCharacteristic.PROPERTY_EXTENDED_PROPS;
        }
        return properties;
    }

    private int parseCharacteristicPermissions(JSObject propertiesObj) {
        int permissions = 0;
        if (propertiesObj == null) {
            return permissions;
        }
        if (propertiesObj.getBoolean("read", false)) {
            permissions |= BluetoothGattCharacteristic.PERMISSION_READ;
        }
        if (propertiesObj.getBoolean("write", false) || propertiesObj.getBoolean("writeWithoutResponse", false)) {
            permissions |= BluetoothGattCharacteristic.PERMISSION_WRITE;
        }
        return permissions;
    }

    private String characteristicKey(BluetoothGattCharacteristic characteristic) {
        synchronized (peripheralStateLock) {
            for (Map.Entry<String, BluetoothGattCharacteristic> entry : localGattCharacteristics.entrySet()) {
                if (entry.getValue().equals(characteristic)) {
                    return entry.getKey();
                }
            }
            return null;
        }
    }

    private final BluetoothGattServerCallback gattServerCallback = new BluetoothGattServerCallback() {
        @Override
        public void onConnectionStateChange(BluetoothDevice device, int status, int newState) {
            String deviceId = device.getAddress();
            boolean connected = newState == BluetoothProfile.STATE_CONNECTED;
            boolean disconnected = newState == BluetoothProfile.STATE_DISCONNECTED;
            if (!connected && !disconnected) {
                return;
            }
            synchronized (peripheralStateLock) {
                if (connected) {
                    connectedCentrals.put(deviceId, device);
                } else {
                    connectedCentrals.remove(deviceId);
                }
            }
            JSObject event = new JSObject();
            event.put("deviceId", deviceId);
            notifyListeners(connected ? "centralConnected" : "centralDisconnected", event);
        }

        @Override
        public void onCharacteristicReadRequest(BluetoothDevice device, int requestId, int offset, BluetoothGattCharacteristic characteristic) {
            String key;
            synchronized (peripheralStateLock) {
                key = characteristicKey(characteristic);
            }
            if (key != null) {
                String[] parts = key.split("/", 2);
                JSObject event = new JSObject();
                event.put("deviceId", device.getAddress());
                event.put("service", parts[0]);
                event.put("characteristic", parts[1]);
                notifyListeners("gattCharacteristicReadRequest", event);
            }

            synchronized (peripheralStateLock) {
                if (gattServer != null) {
                    byte[] value = characteristic.getValue();
                    if (value == null) {
                        value = new byte[0];
                    }
                    gattServer.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value);
                }
            }
        }

        @Override
        public void onCharacteristicWriteRequest(
            BluetoothDevice device,
            int requestId,
            BluetoothGattCharacteristic characteristic,
            boolean preparedWrite,
            boolean responseNeeded,
            int offset,
            byte[] value
        ) {
            String key;
            synchronized (peripheralStateLock) {
                characteristic.setValue(value);
                key = characteristicKey(characteristic);
            }
            if (key != null) {
                String[] parts = key.split("/", 2);
                JSObject event = new JSObject();
                event.put("deviceId", device.getAddress());
                event.put("service", parts[0]);
                event.put("characteristic", parts[1]);
                event.put("value", bytesToJsArray(value));
                notifyListeners("gattCharacteristicWriteRequest", event);
            }

            if (responseNeeded) {
                synchronized (peripheralStateLock) {
                    if (gattServer != null) {
                        gattServer.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value);
                    }
                }
            }
        }

        @Override
        public void onDescriptorWriteRequest(
            BluetoothDevice device,
            int requestId,
            BluetoothGattDescriptor descriptor,
            boolean preparedWrite,
            boolean responseNeeded,
            int offset,
            byte[] value
        ) {
            synchronized (peripheralStateLock) {
                descriptor.setValue(value);
                if (responseNeeded && gattServer != null) {
                    gattServer.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value);
                }
            }
        }
    };

    private JSArray bytesToJsArray(byte[] bytes) {
        JSArray array = new JSArray();
        if (bytes != null) {
            for (byte b : bytes) {
                array.put(b & 0xFF);
            }
        }
        return array;
    }
}
