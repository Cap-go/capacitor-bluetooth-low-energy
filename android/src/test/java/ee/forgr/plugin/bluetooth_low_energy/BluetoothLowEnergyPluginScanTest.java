package ee.forgr.plugin.bluetooth_low_energy;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.Manifest;
import android.app.Application;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.content.Context;
import android.os.Build;
import androidx.test.core.app.ApplicationProvider;
import com.getcapacitor.PluginCall;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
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
public class BluetoothLowEnergyPluginScanTest {

    private BluetoothLowEnergyPlugin plugin;

    @Before
    public void setUp() {
        Context context = ApplicationProvider.getApplicationContext();
        ShadowApplication shadowApplication = Shadows.shadowOf((Application) context);
        shadowApplication.grantPermissions(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_CONNECT
        );

        plugin = spy(new BluetoothLowEnergyPlugin());
        doReturn(context).when(plugin).getContext();
        plugin.load();
    }

    @Test
    public void startScan_rejectsWhenBluetoothIsOff() {
        BluetoothLeScanner scanner = mock(BluetoothLeScanner.class);
        doThrow(new IllegalStateException("BT Adapter is not turned ON")).when(scanner).startScan(any(ScanCallback.class));
        setField(plugin, "bluetoothLeScanner", scanner);

        PluginCall call = mock(PluginCall.class);
        when(call.getArray("services")).thenReturn(null);
        when(call.getDouble("timeout", 0.0)).thenReturn(0.0);
        when(call.getBoolean("allowDuplicates", false)).thenReturn(false);

        plugin.startScan(call);

        ArgumentCaptor<String> message = ArgumentCaptor.forClass(String.class);
        verify(call).reject(message.capture());
        assertTrue(message.getValue().startsWith("Bluetooth is off:"));
        assertFalse(getBooleanField(plugin, "isScanning"));
        assertNull(getField(plugin, "scanCallback"));
    }

    @Test
    public void stopScan_resolvesWhenStopScanThrowsIllegalStateException() {
        BluetoothLeScanner scanner = mock(BluetoothLeScanner.class);
        ScanCallback callback = mock(ScanCallback.class);
        doThrow(new IllegalStateException("BT Adapter is not turned ON")).when(scanner).stopScan(callback);

        setField(plugin, "bluetoothLeScanner", scanner);
        setField(plugin, "scanCallback", callback);
        setBooleanField(plugin, "isScanning", true);

        PluginCall call = mock(PluginCall.class);
        plugin.stopScan(call);

        verify(call).resolve();
        assertFalse(getBooleanField(plugin, "isScanning"));
        assertNull(getField(plugin, "scanCallback"));
    }

    @Test
    public void stopScanInternal_doesNotThrowWhenBluetoothIsOff() throws Exception {
        BluetoothLeScanner scanner = mock(BluetoothLeScanner.class);
        ScanCallback callback = mock(ScanCallback.class);
        doThrow(new IllegalStateException("BT Adapter is not turned ON")).when(scanner).stopScan(callback);

        setField(plugin, "bluetoothLeScanner", scanner);
        setField(plugin, "scanCallback", callback);
        setBooleanField(plugin, "isScanning", true);

        Method stopScanInternal = BluetoothLowEnergyPlugin.class.getDeclaredMethod("stopScanInternal");
        stopScanInternal.setAccessible(true);
        stopScanInternal.invoke(plugin);

        assertFalse(getBooleanField(plugin, "isScanning"));
        assertNull(getField(plugin, "scanCallback"));
    }

    @Test
    public void scanTimeoutStop_doesNotThrowWhenBluetoothIsOff() {
        BluetoothLeScanner scanner = mock(BluetoothLeScanner.class);
        doNothing().when(scanner).startScan(any(ScanCallback.class));
        doThrow(new IllegalStateException("BT Adapter is not turned ON")).when(scanner).stopScan(any(ScanCallback.class));
        setField(plugin, "bluetoothLeScanner", scanner);

        PluginCall call = mock(PluginCall.class);
        when(call.getArray("services")).thenReturn(null);
        when(call.getDouble("timeout", 0.0)).thenReturn(100.0);
        when(call.getBoolean("allowDuplicates", false)).thenReturn(false);

        plugin.startScan(call);
        verify(call).resolve();

        Runnable timeoutRunnable = (Runnable) getField(plugin, "scanTimeoutRunnable");
        assertNotNull(timeoutRunnable);
        timeoutRunnable.run();

        assertFalse(getBooleanField(plugin, "isScanning"));
        assertNull(getField(plugin, "scanTimeoutRunnable"));
    }

    private static void setField(Object target, String name, Object value) {
        try {
            Field field = target.getClass().getDeclaredField(name);
            field.setAccessible(true);
            field.set(target, value);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }

    private static void setBooleanField(Object target, String name, boolean value) {
        try {
            Field field = target.getClass().getDeclaredField(name);
            field.setAccessible(true);
            field.setBoolean(target, value);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }

    private static boolean getBooleanField(Object target, String name) {
        try {
            Field field = target.getClass().getDeclaredField(name);
            field.setAccessible(true);
            return field.getBoolean(target);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }

    private static Object getField(Object target, String name) {
        try {
            Field field = target.getClass().getDeclaredField(name);
            field.setAccessible(true);
            return field.get(target);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
    }
}