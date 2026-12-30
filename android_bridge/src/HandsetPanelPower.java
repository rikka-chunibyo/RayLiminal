package io.github.rikkachunibyo.rayliminal;

import android.app.KeyguardManager;
import android.content.Context;
import android.hardware.display.DisplayManager;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.view.Display;
import android.view.SurfaceControl;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

final class HandsetPanelPower {
    // Hidden Android 13 Display types and SurfaceControl power modes.
    private static final int TYPE_INTERNAL = 1;
    private static final int TYPE_EXTERNAL = 2;
    private static final int POWER_OFF = 0;
    private static final int POWER_NORMAL = 2;

    private final Context context;
    private Long blankedPanelId;

    HandsetPanelPower(Context context) {
        this.context = context;
    }

    String setBlanked(boolean blank, int outputId) {
        if (Build.VERSION.SDK_INT != 33) return "Phone panel control is supported here on Android 13.";
        if (!blank && blankedPanelId == null) return "";
        try {
            if (context.getSystemService(KeyguardManager.class).isKeyguardLocked()
                    || !context.getSystemService(PowerManager.class).isInteractive()) {
                if (!blank) blankedPanelId = null;
                return blank ? "Unlock the phone before blanking its screen." : "";
            }
            DisplayManager manager = context.getSystemService(DisplayManager.class);
            Display handset = manager.getDisplay(Display.DEFAULT_DISPLAY);
            long panelId = physicalId(handset, TYPE_INTERNAL);
            if (blank) {
                Display glasses = manager.getDisplay(outputId);
                if (outputId == Display.DEFAULT_DISPLAY || handset.getState() != Display.STATE_ON
                        || glasses == null || glasses.getState() != Display.STATE_ON
                        || panelId == physicalId(glasses, TYPE_EXTERNAL)) {
                    return "The phone and a separate wired display must be active.";
                }
            } else if (panelId != blankedPanelId.longValue()) {
                blankedPanelId = null;
                return "The active phone panel changed. Press the Side button to wake it.";
            }
            IBinder token = (IBinder) SurfaceControl.class.getMethod("getPhysicalDisplayToken", long.class)
                    .invoke(null, panelId);
            if (token == null) return "Android did not provide a token for the phone panel.";
            SurfaceControl.class.getMethod("setDisplayPowerMode", IBinder.class, int.class)
                    .invoke(null, token, blank ? POWER_OFF : POWER_NORMAL);
            blankedPanelId = blank ? panelId : null;
            return "";
        } catch (ReflectiveOperationException | RuntimeException error) {
            Throwable cause = error instanceof InvocationTargetException && error.getCause() != null
                    ? error.getCause() : error;
            String detail = cause.getMessage();
            return detail == null ? cause.getClass().getSimpleName() : detail;
        }
    }

    private static long physicalId(Display display, int expectedType) throws ReflectiveOperationException {
        if (display == null || !display.isValid()
                || (int) Display.class.getMethod("getType").invoke(display) != expectedType) {
            throw new IllegalStateException(expectedType == TYPE_INTERNAL
                    ? "Could not verify the active built-in phone display."
                    : "Could not verify a separate active wired display.");
        }
        Object address = Display.class.getMethod("getAddress").invoke(display);
        Class<?> physicalAddress = Class.forName("android.view.DisplayAddress$Physical");
        if (!physicalAddress.isInstance(address)) {
            throw new IllegalStateException("Android did not report a physical display address.");
        }
        Method id = physicalAddress.getMethod("getPhysicalDisplayId");
        return (long) id.invoke(address);
    }
}
