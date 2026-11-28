package ee.forgr.plugin.bluetooth_low_energy;

import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.Manifest;
import android.app.Application;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattService;
import android.content.Context;
import android.os.Build;
import androidx.test.core.app.ApplicationProvider;
import com.getcapacitor.JSArray;
import com.getcapacitor.PluginCall;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.Shadows;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowApplication;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = Build.VERSION_CODES.S)
public class BluetoothLowEnergyPluginGattTest {

    private static final String SERVICE_UUID = "0000180d-0000-1000-8000-00805f9b34fb";
    private static final String CHARACTERISTIC_UUID = "00002a37-0000-1000-8000-00805f9b34fb";

    private BluetoothLowEnergyPlugin plugin;

    @Before
    public void setUp() {
        Context context = ApplicationProvider.getApplicationContext();
        ShadowApplication shadowApplication = Shadows.shadowOf((Application) context);
        shadowApplication.grantPermissions(
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.BLUETOOTH_ADVERTISE
        );

        plugin = spy(new BluetoothLowEnergyPlugin());
        doReturn(context).when(plugin).getContext();
        plugin.load();
    }

    @Test
    public void removeGattService_rejectsAfterAdapterOffWithoutThrowing() throws Exception {
        BluetoothGattServer server = mock(BluetoothGattServer.class);
        BluetoothGattService service = new BluetoothGattService(
            UUID.fromString(SERVICE_UUID),
            BluetoothGattService.SERVICE_TYPE_PRIMARY
        );
        setField(plugin, "gattServer", server);
        getServiceMap(plugin).put(SERVICE_UUID, service);

        invokeAdapterStateChanged(plugin, false);

        PluginCall call = mock(PluginCall.class);
        when(call.getString("service")).thenReturn(SERVICE_UUID);
        plugin.removeGattService(call);

        ArgumentCaptor<String> message = ArgumentCaptor.forClass(String.class);
        verify(call).reject(message.capture());
        verify(call, never()).resolve();
        assertTrue(message.getValue().contains("GATT server is not initialized"));
        assertNull(getField(plugin, "gattServer"));
    }

    @Test
    public void setGattCharacteristicValue_rejectsAfterAdapterOffWithoutThrowing() throws Exception {
        BluetoothGattCharacteristic characteristic = new BluetoothGattCharacteristic(
            UUID.fromString(CHARACTERISTIC_UUID),
            BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_READ
        );
        getCharacteristicMap(plugin).put(SERVICE_UUID + "/" + CHARACTERISTIC_UUID, characteristic);
        setField(plugin, "gattServer", mock(BluetoothGattServer.class));

        invokeAdapterStateChanged(plugin, false);

        PluginCall call = mock(PluginCall.class);
        when(call.getString("service")).thenReturn(SERVICE_UUID);
        when(call.getString("characteristic")).thenReturn(CHARACTERISTIC_UUID);
        when(call.getArray("value")).thenReturn(new JSArray("[1]"));

        plugin.setGattCharacteristicValue(call);

        ArgumentCaptor<String> message = ArgumentCaptor.forClass(String.class);
        verify(call).reject(message.capture());
        verify(call, never()).resolve();
        assertTrue(message.getValue().contains("Characteristic not found"));
    }

    @Test
    public void notifyGattCharacteristicChanged_rejectsAfterAdapterOffWithoutThrowing() throws Exception {
        BluetoothGattCharacteristic characteristic = new BluetoothGattCharacteristic(
            UUID.fromString(CHARACTERISTIC_UUID),
            BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ
        );
        getCharacteristicMap(plugin).put(SERVICE_UUID + "/" + CHARACTERISTIC_UUID, characteristic);
        setField(plugin, "gattServer", mock(BluetoothGattServer.class));

        invokeAdapterStateChanged(plugin, false);

        PluginCall call = mock(PluginCall.class);
        when(call.getString("service")).thenReturn(SERVICE_UUID);
        when(call.getString("characteristic")).thenReturn(CHARACTERISTIC_UUID);
        when(call.getString("deviceId")).thenReturn(null);
        when(call.getArray("value")).thenReturn(new JSArray("[1]"));

        plugin.notifyGattCharacteristicChanged(call);

        ArgumentCaptor<String> message = ArgumentCaptor.forClass(String.class);
        verify(call).reject(message.capture());
        verify(call, never()).resolve();
        assertTrue(message.getValue().contains("GATT server is not initialized"));
    }

    @Test
    public void removeGattService_doesNotNpeWhenAdapterTurnsOffDuringMapRemove() throws Exception {
        BluetoothGattServer server = mock(BluetoothGattServer.class);
        when(server.removeService(any(BluetoothGattService.class))).thenReturn(true);
        BluetoothGattService service = new BluetoothGattService(
            UUID.fromString(SERVICE_UUID),
            BluetoothGattService.SERVICE_TYPE_PRIMARY
        );

        CyclicBarrier afterNullCheck = new CyclicBarrier(2);
        Map<String, BluetoothGattService> services = new HashMap<String, BluetoothGattService>() {
            @Override
            public BluetoothGattService remove(Object key) {
                try {
                    afterNullCheck.await(5, TimeUnit.SECONDS);
                } catch (Exception e) {
                    throw new AssertionError(e);
                }
                return super.remove(key);
            }
        };
        services.put(SERVICE_UUID, service);

        setField(plugin, "gattServer", server);
        setField(plugin, "localGattServices", services);

        PluginCall call = mock(PluginCall.class);
        when(call.getString("service")).thenReturn(SERVICE_UUID);

        AtomicReference<Throwable> removeError = new AtomicReference<>();
        Thread removeThread = new Thread(() -> {
            try {
                plugin.removeGattService(call);
            } catch (Throwable t) {
                removeError.set(t);
            }
        });
        Thread shutdownThread = new Thread(() -> {
            try {
                afterNullCheck.await(5, TimeUnit.SECONDS);
                invokeAdapterStateChanged(plugin, false);
            } catch (Throwable t) {
                removeError.compareAndSet(null, t);
            }
        });

        removeThread.start();
        shutdownThread.start();
        removeThread.join(TimeUnit.SECONDS.toMillis(10));
        shutdownThread.join(TimeUnit.SECONDS.toMillis(10));

        assertNull("removeGattService or shutdown threw: " + removeError.get(), removeError.get());
        assertTrue("remove thread did not finish", !removeThread.isAlive());
        assertTrue("shutdown thread did not finish", !shutdownThread.isAlive());
        verify(call).resolve();
        verify(call, never()).reject(anyString());
        assertNull(getField(plugin, "gattServer"));
        verify(server).removeService(service);
    }

    @SuppressWarnings("unchecked")
    private static Map<String, BluetoothGattService> getServiceMap(Object target) {
        return (Map<String, BluetoothGattService>) getField(target, "localGattServices");
    }

    @SuppressWarnings("unchecked")
    private static Map<String, BluetoothGattCharacteristic> getCharacteristicMap(Object target) {
        return (Map<String, BluetoothGattCharacteristic>) getField(target, "localGattCharacteristics");
    }

    private static void invokeAdapterStateChanged(Object target, boolean enabled) throws Exception {
        Method method = BluetoothLowEnergyPlugin.class.getDeclaredMethod("adapterStateChanged", boolean.class);
        method.setAccessible(true);
        method.invoke(target, enabled);
    }

    private static void setField(Object target, String name, Object value) {
        try {
            Field field = BluetoothLowEnergyPlugin.class.getDeclaredField(name);
            field.setAccessible(true);
            field.set(target, value);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }

    private static Object getField(Object target, String name) {
        try {
            Field field = BluetoothLowEnergyPlugin.class.getDeclaredField(name);
            field.setAccessible(true);
            return field.get(target);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }
}
