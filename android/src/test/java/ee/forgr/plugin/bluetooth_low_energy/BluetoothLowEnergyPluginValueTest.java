package ee.forgr.plugin.bluetooth_low_energy;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertSame;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.timeout;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import androidx.test.core.app.ApplicationProvider;
import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.PluginCall;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

/** A characteristic that is written and notifies at the same time must not mix the two values up. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = Build.VERSION_CODES.TIRAMISU)
public class BluetoothLowEnergyPluginValueTest {

    private static final String DEVICE = "AA:BB:CC:DD:EE:01";
    private static final UUID SERVICE = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb");
    private static final UUID CHARACTERISTIC = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb");
    private static final UUID CONFIG = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static final byte[] OUTGOING = { 9, 9, 9 };
    private static final byte[] INCOMING = { 1, 2 };

    private final List<String> events = new ArrayList<>();
    private BluetoothLowEnergyPlugin plugin;
    private BluetoothGattCallback callback;
    private BluetoothDevice device;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic characteristic;
    private BluetoothGattDescriptor descriptor;

    @Before
    public void setUp() throws Exception {
        plugin = new BluetoothLowEnergyPlugin() {
            @Override
            public Context getContext() {
                return ApplicationProvider.getApplicationContext();
            }

            @Override
            protected void notifyListeners(String eventName, JSObject data) {
                events.add(eventName + " " + data.opt("value"));
            }
        };
        callback = (BluetoothGattCallback) field("gattCallback").get(plugin);

        BluetoothGattService service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        characteristic = new BluetoothGattCharacteristic(
            CHARACTERISTIC,
            BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_WRITE
        );
        descriptor = new BluetoothGattDescriptor(CONFIG, BluetoothGattDescriptor.PERMISSION_WRITE);
        characteristic.addDescriptor(descriptor);
        service.addCharacteristic(characteristic);

        device = mock(BluetoothDevice.class);
        when(device.getAddress()).thenReturn(DEVICE);
        gatt = mock(BluetoothGatt.class);
        when(gatt.getDevice()).thenReturn(device);
        when(gatt.getService(SERVICE)).thenReturn(service);
        when(gatt.getServices()).thenReturn(List.of(service));
        @SuppressWarnings("unchecked")
        Map<String, BluetoothGatt> connected = (Map<String, BluetoothGatt>) field("connectedGatts").get(plugin);
        connected.put(DEVICE, gatt);
        @SuppressWarnings("unchecked")
        Map<String, BluetoothDevice> discovered = (Map<String, BluetoothDevice>) field("discoveredDevices").get(plugin);
        discovered.put(DEVICE, device);
    }

    @Test
    public void notificationIsNotReplacedByAWrite() {
        characteristic.setValue(OUTGOING);

        callback.onCharacteristicChanged(gatt, characteristic, INCOMING);

        assertEquals(List.of("characteristicChanged [1,2]"), events);
    }

    @Test
    public void writeIsNotReplacedByANotification() {
        characteristic.setValue(INCOMING);

        plugin.writeCharacteristic(write());

        verify(gatt).writeCharacteristic(characteristic, OUTGOING, BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE);
        assertArrayEquals(INCOMING, characteristic.getValue());
    }

    @Test
    public void subscriptionPassesItsValueAlong() {
        plugin.startCharacteristicNotifications(call());

        verify(gatt).writeDescriptor(descriptor, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
    }

    @Test
    @Config(sdk = Build.VERSION_CODES.S)
    public void olderAndroidKeepsTheValueInTheCharacteristic() {
        plugin.writeCharacteristic(write());

        verify(gatt).writeCharacteristic(argThat((BluetoothGattCharacteristic c) -> c == characteristic));
        assertArrayEquals(OUTGOING, characteristic.getValue());
        assertEquals(BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE, characteristic.getWriteType());

        characteristic.setValue(INCOMING);
        callback.onCharacteristicChanged(gatt, characteristic);
        assertEquals(List.of("characteristicChanged [1,2]"), events);
    }

    @Test
    public void callbacksKeepTheirOwnThread() {
        plugin.connect(connect());

        verify(device).connectGatt(any(), eq(false), eq(callback));
    }

    @Test
    @Config(sdk = Build.VERSION_CODES.S)
    public void olderAndroidDeliversCallbacksOnTheThreadOfTheCalls() {
        HandlerThread calls = new HandlerThread("calls");
        calls.start();
        new Handler(calls.getLooper()).post(() -> plugin.connect(connect()));

        ArgumentCaptor<Handler> handler = ArgumentCaptor.forClass(Handler.class);
        verify(device, timeout(5000)).connectGatt(
            any(),
            eq(false),
            eq(callback),
            eq(BluetoothDevice.TRANSPORT_AUTO),
            eq(BluetoothDevice.PHY_LE_1M_MASK),
            handler.capture()
        );
        assertSame(calls.getLooper(), handler.getValue().getLooper());
        calls.quit();
    }

    private PluginCall connect() {
        PluginCall call = call();
        when(call.getBoolean("autoConnect", false)).thenReturn(false);
        return call;
    }

    private PluginCall call() {
        PluginCall call = mock(PluginCall.class);
        when(call.getString("deviceId")).thenReturn(DEVICE);
        when(call.getString("service")).thenReturn(SERVICE.toString());
        when(call.getString("characteristic")).thenReturn(CHARACTERISTIC.toString());
        return call;
    }

    private PluginCall write() {
        PluginCall call = call();
        JSArray value = new JSArray();
        for (byte b : OUTGOING) {
            value.put(b);
        }
        when(call.getArray("value")).thenReturn(value);
        when(call.getString("type", "withResponse")).thenReturn("withoutResponse");
        return call;
    }

    private static Field field(String name) throws Exception {
        Field field = BluetoothLowEnergyPlugin.class.getDeclaredField(name);
        field.setAccessible(true);
        return field;
    }
}
