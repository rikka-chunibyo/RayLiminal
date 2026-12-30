package io.github.rikkachunibyo.rayliminal;

import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.hardware.display.VirtualDisplayConfig;
import android.os.Binder;
import android.os.Build;
import android.os.Process;
import android.view.Display;
import android.view.Surface;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

public final class PanelService extends IPanelService.Stub {
    private static final int SHELL_UID = 2000;
    private static final int DESTROY_CONTENT_ON_REMOVAL = 1 << 8;
    private static final int TRUSTED_DISPLAY = 1 << 10; // AOSP VIRTUAL_DISPLAY_FLAG_TRUSTED.
    private static final Pattern PACKAGE = Pattern.compile("[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+");
    private static final Pattern PRINTABLE = Pattern.compile("[A-Za-z0-9 @.,!?_+:/\\-]{1,160}");
    private final java.util.Map<Integer, VirtualDisplay> displays = new java.util.HashMap<>();
    private final java.util.Map<Integer, android.util.Size> sizes = new java.util.HashMap<>();
    private final int appUid;
    private final Context shell;
    private final HandsetPanelPower handsetPanelPower;

    public PanelService(Context context) throws Exception {
        appUid = context.getApplicationInfo().uid;
        if (Process.myUid() != SHELL_UID) throw new SecurityException("Start Shizuku in ADB mode.");
        shell = context.createPackageContext("com.android.shell", 0);
        handsetPanelPower = new HandsetPanelPower(shell);
    }

    @Override public synchronized int createPanel(int index, Surface surface, int width, int height, int fps) {
        enforceCaller();
        if (index < 0 || surface == null || !surface.isValid()) {
            throw new IllegalArgumentException("Invalid panel surface.");
        }
        if (!((width == 960 && height == 540) || (width == 1280 && height == 720)
                || (width == 1920 && height == 1080) || (width == 2560 && height == 1440))) {
            throw new IllegalArgumentException("Unsupported panel resolution.");
        }
        if (displays.get(index) != null) throw new IllegalStateException("This panel already exists.");
        long token = Binder.clearCallingIdentity();
        try {
            DisplayManager manager = shell.getSystemService(DisplayManager.class);
            int flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC
                    | DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY
                    | DESTROY_CONTENT_ON_REMOVAL;
            if (shell.checkSelfPermission("android.permission.ADD_TRUSTED_DISPLAY")
                    == PackageManager.PERMISSION_GRANTED) flags |= TRUSTED_DISPLAY;
            String name = "RayLiminal app " + (index + 1);
            int density = height >= 1080 ? 240 : 160;
            VirtualDisplay created;
            if (fps > 60 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                // Android runs a virtual display at 60 Hz unless a rate is requested.
                created = manager.createVirtualDisplay(
                        new VirtualDisplayConfig.Builder(name, width, height, density)
                                .setSurface(surface).setFlags(flags).setRequestedRefreshRate(fps).build());
            } else {
                created = manager.createVirtualDisplay(name, width, height, density, surface, flags);
            }
            if (created == null) throw new IllegalStateException("Android did not create the display.");
            displays.put(index, created);
            sizes.put(index, new android.util.Size(width, height));
            return created.getDisplay().getDisplayId();
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    @Override public synchronized void releasePanel(int index, int displayId) {
        enforceCaller();
        VirtualDisplay panel = display(index, displayId);
        long token = Binder.clearCallingIdentity();
        try {
            panel.release();
            displays.remove(index);
            sizes.remove(index);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    @Override public synchronized String launch(int index, int displayId, String packageName) {
        enforceCaller();
        display(index, displayId);
        if (!PACKAGE.matcher(packageName).matches()) return "Enter an installed Android package ID.";
        try {
            Intent launch = shell.getPackageManager().getLaunchIntentForPackage(packageName);
            if (launch == null || launch.getComponent() == null) return "No launcher activity found for " + packageName;
            String output = run("/system/bin/am", "start", "-W", "--display", Integer.toString(displayId),
                    "-a", Intent.ACTION_MAIN, "-c", Intent.CATEGORY_LAUNCHER,
                    "-f", "0x10000000", "-n", launch.getComponent().flattenToString());
            for (int attempt = 0; attempt < 5; attempt++) {
                if (PanelTasks.contains(run("/system/bin/dumpsys", "activity", "activities"), displayId, packageName)) return "";
                Thread.sleep(350);
            }
            return "No " + packageName + " task on display " + displayId + ". " + summary(output);
        } catch (Exception error) {
            return error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
        }
    }

    @Override public synchronized String touch(int index, int displayId, int x, int y, int endX, int endY, int duration) {
        enforceCaller();
        display(index, displayId);
        android.util.Size size = sizes.get(index);
        if (!inside(x, y, size) || !inside(endX, endY, size)) return "Touch is outside the virtual display.";
        if (Math.abs(x - endX) + Math.abs(y - endY) < 4) {
            return input(displayId, "tap", Integer.toString(x), Integer.toString(y));
        }
        return input(displayId, "swipe", Integer.toString(x), Integer.toString(y),
                Integer.toString(endX), Integer.toString(endY), Integer.toString(Math.max(100, Math.min(800, duration))));
    }

    @Override public synchronized String key(int index, int displayId, int keyCode) {
        enforceCaller();
        display(index, displayId);
        if (keyCode != 4 && keyCode != 66 && keyCode != 61 && keyCode != 67) return "Unsupported app key.";
        return input(displayId, "keyevent", Integer.toString(keyCode));
    }

    @Override public synchronized String typeText(int index, int displayId, String text) {
        enforceCaller();
        display(index, displayId);
        if (!PRINTABLE.matcher(text).matches()) return "Use up to 160 letters, numbers or common punctuation.";
        return input(displayId, "text", text.replace(" ", "%s"));
    }

    private String input(int displayId, String... verb) {
        ArrayList<String> args = new ArrayList<>(Arrays.asList("/system/bin/input", "-d", Integer.toString(displayId)));
        args.addAll(Arrays.asList(verb));
        try {
            run(args.toArray(new String[0]));
            return "";
        } catch (Exception error) {
            return error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
        }
    }

    private static boolean inside(int x, int y, android.util.Size size) {
        return x >= 0 && y >= 0 && x < size.getWidth() && y < size.getHeight();
    }

    private static String run(String... args) throws Exception {
        java.lang.Process process = new ProcessBuilder(args).redirectErrorStream(true).start();
        StringBuilder output = new StringBuilder();
        Thread reader = new Thread(() -> {
            try (BufferedReader lines = new BufferedReader(new InputStreamReader(process.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = lines.readLine()) != null) {
                    if (output.length() < 1_000_000) output.append(line).append('\n');
                }
            } catch (java.io.IOException ignored) {}
        }, "rayliminal-shell-output");
        reader.setDaemon(true);
        reader.start();
        try {
            if (!process.waitFor(8, TimeUnit.SECONDS)) throw new java.io.IOException("Android command timed out.");
            reader.join(1000);
            if (reader.isAlive()) throw new java.io.IOException("Could not read Android command output.");
            String answer = output.toString();
            if (process.exitValue() != 0 || answer.contains("Error:") || answer.contains("SecurityException")) {
                throw new java.io.IOException(summary(answer));
            }
            return answer;
        } finally {
            if (process.isAlive()) process.destroyForcibly();
        }
    }

    private static String summary(String text) {
        String value = text.trim();
        return value.length() <= 240 ? value : value.substring(0, 240);
    }

    private VirtualDisplay display(int index, int id) {
        if (index < 0 || displays.get(index) == null
                || displays.get(index).getDisplay().getDisplayId() != id) {
            throw new IllegalArgumentException("That display does not belong to RayLiminal.");
        }
        return displays.get(index);
    }

    private void enforceCaller() {
        if (Binder.getCallingUid() != appUid) throw new SecurityException("Only RayLiminal may use this service.");
    }

    @Override public synchronized String setPhonePanelBlanked(boolean blank, int outputDisplayId) {
        enforceCaller();
        long identity = Binder.clearCallingIdentity();
        try {
            return handsetPanelPower.setBlanked(blank, outputDisplayId);
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    @Override public synchronized void destroy() {
        if (Binder.getCallingUid() != Process.myUid()) enforceCaller();
        long identity = Binder.clearCallingIdentity();
        try {
            handsetPanelPower.setBlanked(false, Display.INVALID_DISPLAY);
            for (VirtualDisplay display : displays.values()) if (display != null) display.release();
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
        System.exit(0);
    }
}
