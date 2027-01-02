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
import android.view.KeyEvent;
import android.view.Surface;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;

public final class PanelService extends IPanelService.Stub {
    private static final int SHELL_UID = 2000;
    static final int STANDARD_LAYOUT = 0;
    static final int RESIZABLE_LAYOUT = 1;
    static final int COMPACT_LAYOUT = 2;
    private static final String FREEFORM_WINDOWING_MODE = "5";
    private static final int DESTROY_CONTENT_ON_REMOVAL = 1 << 8;
    private static final int TRUSTED_DISPLAY = 1 << 10; // AOSP VIRTUAL_DISPLAY_FLAG_TRUSTED.
    private static final Pattern PACKAGE = Pattern.compile("[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+");
    private static final Pattern PRINTABLE = Pattern.compile("[A-Za-z0-9 @.,!?_+:/\\-]{1,160}");
    private final java.util.Map<Integer, VirtualDisplay> displays = new java.util.HashMap<>();
    private final java.util.Map<Integer, android.util.Size> sizes = new java.util.HashMap<>();
    private final java.util.Map<Integer, Integer> layouts = new java.util.HashMap<>();
    private final java.util.Map<Integer, Integer> freeformPlacements = new java.util.HashMap<>();
    private final int appUid;
    private final Context shell;
    private final HandsetPanelPower handsetPanelPower;
    private final PanelKeys keys = new PanelKeys();

    public PanelService(Context context) throws Exception {
        appUid = context.getApplicationInfo().uid;
        if (Process.myUid() != SHELL_UID) throw new SecurityException("Start Shizuku in ADB mode.");
        shell = context.createPackageContext("com.android.shell", 0);
        handsetPanelPower = new HandsetPanelPower(shell);
    }

    @Override public synchronized int createPanel(int index, Surface surface, int width, int height, int fps, int layout) {
        enforceCaller();
        validatePanelSurface(index, surface, width, height);
        if (layout < STANDARD_LAYOUT || layout > COMPACT_LAYOUT) {
            throw new IllegalArgumentException("Invalid app layout.");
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
            int density = panelDensity(width, height, layout);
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
            layouts.put(index, layout);
            return created.getDisplay().getDisplayId();
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    private static void validatePanelSurface(int index, Surface surface, int width, int height) {
        if (index < 0 || surface == null || !surface.isValid()) {
            throw new IllegalArgumentException("Invalid panel surface.");
        }
        int longSide = Math.max(width, height);
        int shortSide = Math.min(width, height);
        if (!((longSide == 960 && shortSide == 540) || (longSide == 1280 && shortSide == 720)
                || (longSide == 1920 && shortSide == 1080) || (longSide == 2560 && shortSide == 1440))) {
            throw new IllegalArgumentException("Unsupported panel resolution.");
        }
    }

    private static int panelDensity(int width, int height, int layout) {
        if (layout == COMPACT_LAYOUT && width < height) return Math.round(width * 160f / 420);
        return Math.min(width, height) >= 1080 ? 240 : 160;
    }

    @Override public synchronized void resizePanel(int index, int displayId, Surface surface, int width, int height) {
        enforceCaller();
        validatePanelSurface(index, surface, width, height);
        VirtualDisplay panel = display(index, displayId);
        android.util.Size previous = sizes.get(index);
        int layout = layouts.get(index);
        long token = Binder.clearCallingIdentity();
        try {
            panel.resize(width, height, panelDensity(width, height, layout));
            try {
                panel.setSurface(surface);
            } catch (RuntimeException error) {
                panel.resize(previous.getWidth(), previous.getHeight(),
                        panelDensity(previous.getWidth(), previous.getHeight(), layout));
                throw error;
            }
            sizes.put(index, new android.util.Size(width, height));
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
            layouts.remove(index);
            freeformPlacements.remove(index);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    @Override public synchronized String[] launch(int index, int displayId, String packageName) {
        enforceCaller();
        display(index, displayId);
        if (!PACKAGE.matcher(packageName).matches()) return new String[] {"Enter an installed Android package ID.", ""};
        boolean freeform = layouts.get(index) == RESIZABLE_LAYOUT;
        try {
            Intent launch = shell.getPackageManager().getLaunchIntentForPackage(packageName);
            if (launch == null || launch.getComponent() == null) {
                return new String[] {"No launcher activity found for " + packageName, ""};
            }
            ArrayList<String> command = new ArrayList<>(Arrays.asList("/system/bin/am", "start", "-W",
                    "--display", Integer.toString(displayId)));
            if (freeform) command.addAll(Arrays.asList("--windowingMode", FREEFORM_WINDOWING_MODE));
            command.addAll(Arrays.asList("-a", Intent.ACTION_MAIN, "-c", Intent.CATEGORY_LAUNCHER,
                    "-f", "0x10000000", "-n", launch.getComponent().flattenToString()));
            String output;
            try {
                output = run(command.toArray(new String[0]));
            } catch (TimeoutException error) {
                // A large app can need longer for its first picture. Its task shows whether it started.
                output = error.getMessage();
            }
            for (int attempt = 0; attempt < 5; attempt++) {
                String dump = run("/system/bin/dumpsys", "activity", "activities");
                PanelTasks.Activity task = PanelTasks.find(dump, displayId, packageName);
                if (task != null) {
                    if (!freeform) return new String[] {"", ""};
                    if ("freeform".equals(task.mode)) {
                        return new String[] {"", placeFreeformTask(index, task, sizes.get(index))};
                    }
                    if (attempt == 4) {
                        return new String[] {"", task.mode.isEmpty() ? "unconfirmed" : task.mode};
                    }
                }
                Thread.sleep(350);
            }
            return new String[] {"No " + packageName + " task on display " + displayId + ". " + summary(output), ""};
        } catch (Exception error) {
            String reason = error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
            return new String[] {reason, ""};
        }
    }

    private String placeFreeformTask(int index, PanelTasks.Activity task, android.util.Size size) {
        // Only resize a confirmed freeform task belonging to the app and RayLiminal display.
        if (task.id < 0) return "freeform-unresized";
        int step = freeformPlacements.getOrDefault(index, 0);
        int offset = 8 + 6 * step;
        int x = size.getWidth() * offset / 100;
        int y = size.getHeight() * offset / 100;
        int width = size.getWidth() * 72 / 100;
        int height = size.getHeight() * 72 / 100;
        try {
            run("/system/bin/am", "task", "resize", Integer.toString(task.id),
                    Integer.toString(x), Integer.toString(y),
                    Integer.toString(x + width), Integer.toString(y + height));
            freeformPlacements.put(index, (step + 1) % 4);
            return "freeform";
        } catch (Exception error) {
            return "freeform-unresized";
        }
    }

    @Override public synchronized String touch(int index, int displayId, int x, int y, int endX, int endY, int duration) {
        enforceCaller();
        display(index, displayId);
        android.util.Size size = sizes.get(index);
        if (!inside(x, y, size) || !inside(endX, endY, size)) return "Touch is outside the virtual display.";
        if (Math.abs(x - endX) + Math.abs(y - endY) < 4 && duration < 450) {
            long token = Binder.clearCallingIdentity();
            try {
                keys.tap(displayId, x, y);
                return "";
            } catch (NoSuchMethodException | ClassNotFoundException error) {
                return input(displayId, "tap", Integer.toString(x), Integer.toString(y));
            } catch (Exception error) {
                return PanelKeys.failure(error);
            } finally {
                Binder.restoreCallingIdentity(token);
            }
        }
        return input(displayId, "swipe", Integer.toString(x), Integer.toString(y),
                Integer.toString(endX), Integer.toString(endY), Integer.toString(Math.max(100, Math.min(800, duration))));
    }

    @Override public synchronized String scroll(int index, int displayId, int x, int y, int steps) {
        enforceCaller();
        display(index, displayId);
        if (!inside(x, y, sizes.get(index)) || steps == 0 || steps < -32 || steps > 32) {
            return "Invalid mouse wheel event.";
        }
        long token = Binder.clearCallingIdentity();
        try {
            keys.scroll(displayId, x, y, steps);
            return "";
        } catch (Exception error) {
            return PanelKeys.failure(error);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    @Override public synchronized String key(int index, int displayId, int keyCode, int modifiers) {
        enforceCaller();
        display(index, displayId);
        if (!PanelKeys.supported(keyCode)) return "Unsupported app key.";
        long token = Binder.clearCallingIdentity();
        try {
            return pressKey(displayId, keyCode, modifiers);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    private String pressKey(int displayId, int keyCode, int modifiers) {
        try {
            keys.press(displayId, keyCode, modifiers);
            return "";
        } catch (NoSuchMethodException | ClassNotFoundException error) {
            if (modifiers == 0) return input(displayId, "keyevent", Integer.toString(keyCode));
            return "This Android build did not expose modified keyboard input.";
        } catch (Exception error) {
            return PanelKeys.failure(error);
        }
    }

    @Override public synchronized String typeText(int index, int displayId, String text, boolean enter) {
        enforceCaller();
        display(index, displayId);
        if (text.length() > 160 || text.chars().anyMatch(Character::isISOControl)) {
            return "Use up to 160 printable characters.";
        }
        long token = Binder.clearCallingIdentity();
        try {
            if (!text.isEmpty()) {
                try {
                    if (!keys.text(displayId, text)) return "The Android virtual keyboard cannot type this text.";
                } catch (NoSuchMethodException | ClassNotFoundException error) {
                    if (!PRINTABLE.matcher(text).matches()) return "This Android build can type only common characters.";
                    String failure = input(displayId, "text", text.replace(" ", "%s"));
                    if (!failure.isEmpty()) return failure;
                }
            }
            return enter ? pressKey(displayId, KeyEvent.KEYCODE_ENTER, 0) : "";
        } catch (Exception error) {
            return PanelKeys.failure(error);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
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
            if (!process.waitFor(8, TimeUnit.SECONDS)) throw new TimeoutException("Android command timed out.");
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
