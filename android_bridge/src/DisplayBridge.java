package io.github.rikkachunibyo.rayliminal;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Presentation;
import android.content.Context;
import android.content.ComponentName;
import android.content.ServiceConnection;
import android.content.pm.PackageManager;
import android.os.IBinder;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.RectF;
import android.graphics.drawable.Drawable;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Display;
import android.view.Gravity;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextClock;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicReference;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import android.content.Intent;
import android.content.pm.ResolveInfo;
import rikka.shizuku.Shizuku;

public final class DisplayBridge {
    public static final int WIDTH = 1920;
    public static final int HEIGHT = 1080;
    private final Activity activity;
    private final DisplayManager manager;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ConcurrentHashMap<Integer, Slot> slots = new ConcurrentHashMap<>();
    private final ExecutorService calls = Executors.newSingleThreadExecutor();
    private final Set<Integer> pending = ConcurrentHashMap.newKeySet();
    private final java.util.Map<Integer, Runnable> waiting = new java.util.LinkedHashMap<>();
    private final Set<Integer> failed = ConcurrentHashMap.newKeySet();
    private final Set<Integer> stopAfterLaunch = ConcurrentHashMap.newKeySet();
    private final Shizuku.UserServiceArgs serviceArgs;
    private volatile IPanelService helper;
    private boolean binding;
    private int bindingAttempt;
    private boolean permissionPending;
    private boolean closed;
    private static final int SHIZUKU_PERMISSION = 41;
    private final Shizuku.OnBinderReceivedListener binderReceived =
            () -> ui.post(() -> connectOnUi(!waiting.isEmpty()));
    private final Shizuku.OnBinderDeadListener binderDead =
            () -> ui.post(this::onShizukuDisconnected);
    private final Shizuku.OnRequestPermissionResultListener permission = (code, result) -> {
        if (code != SHIZUKU_PERMISSION) return;
        ui.post(() -> {
            if (closed) return;
            permissionPending = false;
            if (result == PackageManager.PERMISSION_GRANTED) {
                connectOnUi(false);
            } else {
                failed.addAll(waiting.keySet());
                waiting.clear();
                report("Shizuku permission was declined.");
            }
        });
    };
    private final ServiceConnection connection = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName name, IBinder binder) {
            if (closed || !binding) return;
            helper = IPanelService.Stub.asInterface(binder);
            report("Shizuku connected. Open an app in the selected panel.");
            java.util.List<Runnable> launches = new java.util.ArrayList<>(waiting.values());
            waiting.clear();
            launches.forEach(Runnable::run);
        }

        @Override public void onServiceDisconnected(ComponentName name) {
            ui.post(DisplayBridge.this::onShizukuDisconnected);
        }
    };
    private volatile String[] message = {"Connect a display or start a virtual panel."};
    private volatile FrameView output;
    private Presentation presentation;

    private static final class Slot {
        int width = WIDTH;
        int height = HEIGHT;
        int fps = 60;
        volatile boolean hasFreeformApp;
        long nextFrame;
        Image waiting;
        boolean scheduled;
        final AtomicReference<byte[]> frame = new AtomicReference<>();
        byte[] outputPixels;
        ImageReader reader;
        VirtualDisplay display;
        Presentation pattern;
        volatile IPanelService owner;
        volatile int displayId = Display.INVALID_DISPLAY;
    }

    public DisplayBridge(Activity activity) {
        this.activity = activity;
        manager = (DisplayManager) activity.getSystemService(Context.DISPLAY_SERVICE);
        serviceArgs = new Shizuku.UserServiceArgs(new ComponentName(activity, PanelService.class))
                .tag("rayliminal-panels").processNameSuffix("panel-service").version(15).daemon(false);
        Shizuku.addRequestPermissionResultListener(permission);
        Shizuku.addBinderDeadListener(binderDead);
        Shizuku.addBinderReceivedListenerSticky(binderReceived);
    }

    public String[] status() {
        return message;
    }

    private void report(String template, String... values) {
        String[] status = new String[values.length + 1];
        status[0] = template;
        System.arraycopy(values, 0, status, 1, values.length);
        message = status;
    }

    public boolean isShizukuConnected() {
        return helper != null;
    }

    public boolean isPresenting() {
        return output != null;
    }

    public boolean isPanelActive(int index) {
        Slot slot = slots.get(index);
        return slot != null && slot.displayId != Display.INVALID_DISPLAY;
    }

    public int[] activePanels() {
        return slots.keySet().stream().filter(this::isPanelActive).mapToInt(Integer::intValue).toArray();
    }

    public String[] installedApps() {
        PackageManager manager = activity.getPackageManager();
        Intent launcher = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        java.util.Map<String, String> labels = new java.util.HashMap<>();
        for (ResolveInfo app : manager.queryIntentActivities(launcher, 0)) {
            String id = app.activityInfo.packageName;
            if (!id.equals(activity.getPackageName())) labels.putIfAbsent(id, app.loadLabel(manager).toString());
        }
        return labels.entrySet().stream()
                .sorted(java.util.Map.Entry.<String, String>comparingByValue(String.CASE_INSENSITIVE_ORDER)
                        .thenComparing(java.util.Map.Entry.comparingByKey()))
                .map(app -> app.getKey() + ":" + app.getValue()).toArray(String[]::new);
    }

    public byte[] appIcon(String packageName) {
        PackageManager packages = activity.getPackageManager();
        Intent launcher = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                .setPackage(packageName);
        try {
            java.util.List<ResolveInfo> entries = packages.queryIntentActivities(launcher, 0);
            if (entries.isEmpty()) return new byte[0];
            Drawable icon = entries.get(0).loadIcon(packages);
            if (icon == null) return new byte[0];
            int edge = 64;
            int sourceWidth = Math.max(icon.getIntrinsicWidth(), 1);
            int sourceHeight = Math.max(icon.getIntrinsicHeight(), 1);
            float scale = edge / (float) Math.max(sourceWidth, sourceHeight);
            int width = Math.max(1, Math.round(sourceWidth * scale));
            int height = Math.max(1, Math.round(sourceHeight * scale));
            int left = (edge - width) / 2;
            int top = (edge - height) / 2;
            Bitmap bitmap = Bitmap.createBitmap(edge, edge, Bitmap.Config.ARGB_8888);
            icon.setBounds(left, top, left + width, top + height);
            icon.draw(new Canvas(bitmap));
            ByteArrayOutputStream png = new ByteArrayOutputStream();
            return bitmap.compress(Bitmap.CompressFormat.PNG, 100, png) ? png.toByteArray() : new byte[0];
        } catch (RuntimeException error) {
            // The app can disappear or its launcher resources can be unavailable.
            return new byte[0];
        }
    }

    public String[] externalDisplays() {
        return java.util.Arrays.stream(manager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION))
                .filter(this::isExternalCandidate)
                .map(display -> display.getDisplayId() + ":" + display.getName())
                .toArray(String[]::new);
    }

    private boolean isExternalCandidate(Display display) {
        if (display.getDisplayId() == activity.getWindowManager().getDefaultDisplay().getDisplayId()
                || (display.getFlags() & Display.FLAG_PRIVATE) != 0) return false;
        for (Slot slot : slots.values()) {
            if (display.getDisplayId() == slot.displayId) return false;
        }
        return true;
    }

    public void startOutput(int id) {
        ui.post(() -> {
            Display target = manager.getDisplay(id);
            if (target == null || !target.isValid() || !isExternalCandidate(target)) {
                report("The selected external display is unavailable.");
                return;
            }
            if (presentation != null && presentation.getDisplay().getDisplayId() == id) return;
            stopOutputOnUi();
            Presentation window = new Presentation(activity, target);
            FrameView view = new FrameView(window.getContext());
            window.setContentView(view);
            configure(window);
            window.setOnDismissListener(dialog -> {
                if (presentation == window) {
                    presentation = null;
                    output = null;
                    stopOutputSession();
                    report("External presentation ended.");
                }
            });
            try {
                window.show();
                view.requestFocus();
                presentation = window;
                output = view;
                report("Presenting on %s", target.getName());
                try {
                    Context context = activity.getApplicationContext();
                    Intent session = new Intent(context, OutputSessionService.class);
                    if (android.os.Build.VERSION.SDK_INT >= 26) context.startForegroundService(session);
                    else context.startService(session);
                } catch (RuntimeException error) {
                    report("External output is running. Android refused background operation: %s", describe(error));
                }
            } catch (RuntimeException error) {
                report("Android refused the external presentation: %s", error.getClass().getSimpleName());
            }
        });
    }

    public void stopOutput() {
        ui.post(this::stopOutputOnUi);
    }

    private void stopOutputOnUi() {
        Presentation old = presentation;
        presentation = null;
        output = null;
        if (old != null) {
            old.dismiss();
            stopOutputSession();
        }
        report("External output stopped.");
    }

    private void stopOutputSession() {
        IPanelService host = helper;
        if (host != null && supportsPhonePanelControl()) {
            calls.execute(() -> {
                try {
                    String failure = host.setPhonePanelBlanked(false, Display.INVALID_DISPLAY);
                    if (!failure.isEmpty()) report("Phone screen control failed: %s", failure);
                } catch (Exception error) {
                    report("Phone screen control failed: %s", describe(error));
                }
            });
        }
        Context context = activity.getApplicationContext();
        try {
            // stopService would crash the app if the service has not shown its notification yet.
            context.startService(new Intent(context, OutputSessionService.class).setAction(OutputSessionService.STOP));
        } catch (RuntimeException ignored) {
            // Android refuses this only when the service is not running.
        }
    }

    public boolean supportsPhonePanelControl() {
        return android.os.Build.VERSION.SDK_INT == 33;
    }

    public void setPhonePanelBlanked(boolean blank) {
        ui.post(() -> {
            if (closed || !supportsPhonePanelControl()) return;
            IPanelService host = helper;
            if (host == null) {
                report("Connect Shizuku, then use the phone screen button again.");
                connectOnUi(true);
                return;
            }
            Presentation destination = presentation;
            if (blank && (destination == null || !destination.getDisplay().isValid())) {
                report("Start external output before blanking the phone screen.");
                return;
            }
            int id = destination == null ? Display.INVALID_DISPLAY : destination.getDisplay().getDisplayId();
            calls.execute(() -> {
                try {
                    String failure = host.setPhonePanelBlanked(blank, id);
                    if (!failure.isEmpty()) {
                        report("Phone screen control failed: %s", failure);
                    } else if (blank) {
                        report("Phone panel off requested. Press the Side button to wake it.");
                    } else {
                        report("Phone panel restore requested.");
                    }
                } catch (Exception error) {
                    report("Phone screen control failed: %s", describe(error));
                }
            });
        });
    }

    public void presentFrame(byte[] pixels, int width, int height, int[] panelIds, float[] corners) {
        FrameView view = output;
        if (view != null && width > 0 && height > 0 && pixels.length == width * height * 4
                && corners.length == panelIds.length * 8) {
            view.submit(new Frame(pixels, width, height, panelIds, corners));
        }
    }

    public void startPanel(int index) {
        ui.post(() -> {
            if (pending.contains(index)) return;
            try {
                Slot slot = slots.computeIfAbsent(index, ignored -> new Slot());
                if (slot.owner != null) {
                    releasePanel(index, slot);
                    slot = new Slot();
                    slots.put(index, slot);
                }
                if (slot.display == null) {
                    slot.reader = ImageReader.newInstance(WIDTH, HEIGHT, PixelFormat.RGBA_8888, 3);
                    Slot receiving = slot;
                    slot.reader.setOnImageAvailableListener(reader -> readFrame(receiving, reader), ui);
                    // OWN_CONTENT_ONLY ensures the phone screen is never mirrored into the panel.
                    int flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY
                            | DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC
                            | DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION;
                    slot.display = manager.createVirtualDisplay(
                            "RayLiminal panel " + (index + 1), WIDTH, HEIGHT, 160,
                            slot.reader.getSurface(), flags);
                    if (slot.display == null) throw new IllegalStateException("No virtual display was created");
                    slot.displayId = slot.display.getDisplay().getDisplayId();
                }
                showPattern(index, slot);
                report("Android virtual display %s is active.", Integer.toString(slot.displayId));
            } catch (RuntimeException error) {
                releasePanel(slots.get(index));
                report("Virtual display unavailable: %s", error.getClass().getSimpleName());
            }
        });
    }

    private void showPattern(int index, Slot slot) {
        if (slot.pattern != null) slot.pattern.dismiss();
        Presentation pattern = new Presentation(activity, slot.display.getDisplay());
        Context context = pattern.getContext();
        LinearLayout layout = new LinearLayout(context);
        layout.setBackgroundColor(0xff122337);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setGravity(Gravity.CENTER);
        TextView title = new TextView(context);
        title.setText("Android virtual display " + (index + 1));
        title.setTextSize(24);
        title.setTextColor(0xff99e2cd);
        layout.addView(title);
        TextClock clock = new TextClock(context);
        clock.setTextSize(34);
        clock.setTextColor(Color.WHITE);
        clock.setFormat12Hour("h:mm:ss a");
        clock.setFormat24Hour("HH:mm:ss");
        layout.addView(clock);
        pattern.setContentView(layout);
        configure(pattern);
        pattern.show();
        slot.pattern = pattern;
    }

    public void connectShizuku() {
        ui.post(() -> connectOnUi(true));
    }

    private void onShizukuDisconnected() {
        permissionPending = false;
        if (closed || !binding) return;
        helper = null;
        binding = false;
        for (Slot slot : slots.values()) {
            if (slot.owner != null) releasePanel(slot);
        }
        report("Shizuku disconnected. Check Shizuku and reconnect.");
    }

    private void connectOnUi(boolean interactive) {
        if (closed || helper != null || binding) return;
        try {
            if (!Shizuku.pingBinder()) {
                if (interactive) report("Start Shizuku in ADB mode to open apps.");
                return;
            }
            if (Shizuku.isPreV11() || Shizuku.getUid() != 2000) {
                if (interactive) report("This preview needs Shizuku started through ADB or Wireless Debugging.");
                return;
            }
            if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
                if (!interactive || permissionPending) return;
                report("Allow RayLiminal in the Shizuku permission dialog.");
                if (!Shizuku.shouldShowRequestPermissionRationale()) {
                    Shizuku.requestPermission(SHIZUKU_PERMISSION);
                    permissionPending = true;
                } else {
                    failed.addAll(waiting.keySet());
                    waiting.clear();
                    report("Shizuku permission was declined.");
                }
                return;
            }
            binding = true;
            int attempt = ++bindingAttempt;
            report("Connecting to Shizuku…");
            Shizuku.bindUserService(serviceArgs, connection);
            ui.postDelayed(() -> {
                if (!closed && binding && helper == null && attempt == bindingAttempt) {
                    binding = false;
                    try {
                        Shizuku.unbindUserService(serviceArgs, connection, true);
                    } catch (RuntimeException ignored) {}
                    report("The Shizuku panel service did not answer. Tap Connect to retry.");
                }
            }, 8000);
        } catch (RuntimeException error) {
            binding = false;
            report("Shizuku connection failed: %s", describe(error));
        }
    }

    public void launchApp(int index, String packageName, int width, int height, int fps, int layout) {
        ui.post(() -> {
            IPanelService host = helper;
            if (host == null) {
                // Open the app once Shizuku answers instead of forgetting the request.
                waiting.put(index, () -> launchApp(index, packageName, width, height, fps, layout));
                connectOnUi(true);
                return;
            }
            if (pending.contains(index)) return;
            Slot previous = slots.computeIfAbsent(index, ignored -> new Slot());
            // Reuse the shell-owned display when switching to a different app in that slot.
            Slot next = previous.owner == host ? previous : new Slot();
            if (next != previous) {
                next.owner = host;
                next.width = width;
                next.height = height;
                next.fps = fps;
                next.reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3);
                next.reader.setOnImageAvailableListener(reader -> readFrame(next, reader), ui);
            }
            pending.add(index);
            failed.remove(index);
            report("Opening %s through Shizuku…", packageName);
            calls.execute(() -> {
                String[] answer;
                try {
                    if (next != previous) {
                        next.displayId = host.createPanel(index, next.reader.getSurface(), next.width,
                                next.height, next.fps, layout);
                    }
                    answer = host.launch(index, next.displayId, packageName);
                } catch (Exception error) {
                    answer = new String[] {describe(error), ""};
                }
                String result = answer[0];
                String mode = answer[1];
                ui.post(() -> {
                    pending.remove(index);
                    if (stopAfterLaunch.remove(index)) {
                        slots.remove(index);
                        releasePanel(index, next);
                        if (next != previous) releasePanel(index, previous);
                        report("Virtual panel stopped.");
                        return;
                    }
                    if (closed || host != helper || !result.isEmpty()) {
                        failed.add(index);
                        if (next != previous) releasePanel(index, next);
                        if (!closed) {
                            if (result.isEmpty()) report("Shizuku disconnected.");
                            else report("Could not open app: %s", result);
                        }
                        return;
                    }
                    if (next != previous) {
                        releasePanel(previous);
                        slots.put(index, next);
                    }
                    next.hasFreeformApp |= isFreeform(mode);
                    reportLaunch(packageName, next.displayId, mode);
                });
            });
        });
    }

    private static boolean isFreeform(String mode) {
        return "freeform".equals(mode) || "freeform-unresized".equals(mode);
    }

    private void reportLaunch(String name, int displayId, String mode) {
        switch (mode) {
            case "freeform":
                report("%s opened in a resizable Android window.", name);
                break;
            case "freeform-unresized":
                report("%s opened in a resizable window. Android did not apply the requested bounds.", name);
                break;
            case "unconfirmed":
                report("Could not verify whether Android opened %s in a resizable window.", name);
                break;
            case "":
                report("%s opened on Android display %s.", name, Integer.toString(displayId));
                break;
            default:
                report("Android opened %s in %s mode instead of a resizable window.", name, mode);
        }
    }

    public boolean canOpenAppOnPanel(int index) {
        Slot slot = slots.get(index);
        return slot != null && slot.hasFreeformApp && isAppPanel(index) && !pending.contains(index);
    }

    public void openAppOnPanel(int index, String packageName) {
        ui.post(() -> {
            if (!canOpenAppOnPanel(index)) {
                report("This resizable screen is unavailable.");
                return;
            }
            Slot slot = slots.get(index);
            IPanelService owner = slot.owner;
            int displayId = slot.displayId;
            pending.add(index);
            report("Opening %s on this screen…", packageName);
            calls.execute(() -> {
                String[] answer;
                try {
                    answer = owner.launch(index, displayId, packageName);
                } catch (Exception error) {
                    answer = new String[] {describe(error), ""};
                }
                String failure = answer[0];
                String mode = answer[1];
                ui.post(() -> {
                    finishPanelOperation(index);
                    if (closed || slots.get(index) != slot || slot.owner != owner) return;
                    if (failure.isEmpty()) reportLaunch(packageName, displayId, mode);
                    else report("Could not open app: %s", failure);
                });
            });
        });
    }

    public boolean canResizePanel(int index) {
        return isAppPanel(index) && !pending.contains(index);
    }

    public boolean resizePanel(int index, int width, int height) {
        Slot previous = slots.get(index);
        if (previous == null || previous.owner == null || !pending.add(index)) return false;
        ui.post(() -> resizeOnUi(index, previous, width, height));
        return true;
    }

    private void resizeOnUi(int index, Slot previous, int width, int height) {
        IPanelService owner = previous.owner;
        if (closed || owner == null || owner != helper || slots.get(index) != previous
                || (previous.width == width && previous.height == height)) {
            finishPanelOperation(index);
            return;
        }
        Slot next = new Slot();
        next.width = width;
        next.height = height;
        next.fps = previous.fps;
        next.hasFreeformApp = previous.hasFreeformApp;
        next.displayId = previous.displayId;
        next.owner = owner;
        try {
            next.reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3);
            next.reader.setOnImageAvailableListener(reader -> readFrame(next, reader), ui);
        } catch (RuntimeException error) {
            releasePanel(next);
            report("Could not resize app: %s", describe(error));
            finishPanelOperation(index);
            return;
        }
        Surface surface = next.reader.getSurface();
        calls.execute(() -> {
            String failure = "";
            try {
                owner.resizePanel(index, next.displayId, surface, width, height);
            } catch (Exception error) {
                failure = describe(error);
            }
            String result = failure;
            ui.post(() -> {
                if (!closed && owner == helper && slots.get(index) == previous && result.isEmpty()) {
                    slots.put(index, next);
                    releasePanel(previous);
                } else {
                    releasePanel(next);
                    if (!closed && !result.isEmpty()) report("Could not resize app: %s", result);
                }
                finishPanelOperation(index);
            });
        });
    }

    private void finishPanelOperation(int index) {
        pending.remove(index);
        if (stopAfterLaunch.remove(index)) {
            Slot slot = slots.remove(index);
            if (slot != null) releasePanel(index, slot);
        }
    }

    public boolean hasLaunchFailed(int index) {
        return failed.contains(index);
    }

    public boolean isAppPanel(int index) {
        Slot slot = slots.get(index);
        return slot != null && slot.owner != null && slot.displayId != Display.INVALID_DISPLAY;
    }

    public void panelTouch(int index, int x, int y, int ex, int ey, int duration) {
        sendInput(index, (owner, id) -> owner.touch(index, id, x, y, ex, ey, duration));
    }

    public void panelScroll(int index, int x, int y, int steps) {
        sendInput(index, (owner, id) -> owner.scroll(index, id, x, y, steps));
    }

    public void panelKey(int index, int key, int modifiers) {
        sendInput(index, (owner, id) -> owner.key(index, id, key, modifiers));
    }

    /** Returns false if nothing can be sent, so the caller can keep the text. */
    public boolean panelText(int index, String text, boolean enter) {
        if (!isAppPanel(index) || pending.contains(index)) {
            report("This screen is unavailable.");
            return false;
        }
        if (!PanelKeys.canType(text)) {
            report("App input failed: %s", "The Android virtual keyboard cannot type this text.");
            return false;
        }
        sendInput(index, (owner, id) -> owner.typeText(index, id, text, enter));
        return true;
    }

    public int[] pollOutputInput() {
        FrameView view = output;
        return view == null ? new int[0] : view.drainInput();
    }

    private interface PanelInput {
        String send(IPanelService owner, int id) throws Exception;
    }

    private void sendInput(int index, PanelInput input) {
        ui.post(() -> {
            if (closed || pending.contains(index)) return;
            Slot slot = slots.get(index);
            if (slot == null) return;
            IPanelService owner = slot.owner;
            int id = slot.displayId;
            if (owner == null || id == Display.INVALID_DISPLAY) {
                report("Open an app in this panel first.");
                return;
            }
            calls.execute(() -> {
                try {
                    String failure = input.send(owner, id);
                    if (!failure.isEmpty()) report("App input failed: %s", failure);
                } catch (Exception error) {
                    report("App input failed: %s", describe(error));
                }
            });
        });
    }

    private static String describe(Exception error) {
        return error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
    }

    public int[] panelSize(int index) {
        Slot slot = slots.get(index);
        return slot == null ? new int[0] : new int[] {slot.width, slot.height};
    }

    public void inspectPanelFrame(int index, String title) {
        ui.post(() -> {
            if (closed || activity.isFinishing()) return;
            Slot slot = slots.get(index);
            byte[] pixels = slot == null ? null : slot.outputPixels;
            if (pixels == null) {
                report("Select an app with a visible picture first.");
                return;
            }
            // Take a still from the ImageReader capture before the Godot texture upload.
            Bitmap snapshot = Bitmap.createBitmap(slot.width, slot.height, Bitmap.Config.ARGB_8888);
            snapshot.setDensity(Bitmap.DENSITY_NONE);
            snapshot.copyPixelsFromBuffer(ByteBuffer.wrap(pixels));
            ImageView image = new ImageView(activity);
            image.setScaleType(ImageView.ScaleType.CENTER);
            image.setImageBitmap(snapshot);
            HorizontalScrollView horizontal = new HorizontalScrollView(activity);
            horizontal.addView(image, new HorizontalScrollView.LayoutParams(slot.width, slot.height));
            ScrollView vertical = new ScrollView(activity);
            vertical.addView(horizontal, new ScrollView.LayoutParams(
                    ScrollView.LayoutParams.MATCH_PARENT, slot.height));
            String dimensions = slot.width + " × " + slot.height;
            new AlertDialog.Builder(activity)
                    .setTitle(title + " · " + dimensions)
                    .setView(vertical)
                    .setPositiveButton(android.R.string.ok, null)
                    .show();
        });
    }

    public byte[] pollPanelFrame(int index) {
        Slot slot = slots.get(index);
        return slot == null ? null : slot.frame.getAndSet(null);
    }

    public void stopPanel(int index) {
        ui.post(() -> {
            waiting.remove(index);
            if (pending.contains(index)) {
                stopAfterLaunch.add(index);
                return;
            }
            Slot slot = slots.remove(index);
            if (slot != null) releasePanel(index, slot);
            report("Virtual panel stopped.");
        });
    }

    public void close() {
        ui.post(() -> {
            if (closed) return;
            closed = true;
            waiting.clear();
            stopOutputOnUi();
            // The app can end before a stop request arrives, and Android would start it again for that.
            activity.stopService(new Intent(activity, OutputSessionService.class));
            slots.forEach(this::releasePanel);
            slots.clear();
            Shizuku.removeBinderReceivedListener(binderReceived);
            Shizuku.removeBinderDeadListener(binderDead);
            Shizuku.removeRequestPermissionResultListener(permission);
            if (binding) {
                try {
                    Shizuku.unbindUserService(serviceArgs, connection, true);
                } catch (RuntimeException ignored) {}
            }
            helper = null;
            calls.shutdown();
        });
    }

    private void releasePanel(int index, Slot slot) {
        IPanelService owner = slot.owner;
        int id = slot.displayId;
        if (owner != null && id != Display.INVALID_DISPLAY && !calls.isShutdown()) {
            calls.execute(() -> {
                try {
                    owner.releasePanel(index, id);
                } catch (Exception ignored) {}
            });
        }
        releasePanel(slot);
    }

    private void releasePanel(Slot slot) {
        slot.displayId = Display.INVALID_DISPLAY;
        if (slot.pattern != null) slot.pattern.dismiss();
        if (slot.display != null) slot.display.release();
        if (slot.waiting != null) slot.waiting.close();
        slot.waiting = null;
        if (slot.reader != null) slot.reader.close();
        slot.pattern = null;
        slot.display = null;
        slot.reader = null;
        slot.owner = null;
        slot.frame.set(null);
        slot.outputPixels = null;
    }

    private void readFrame(Slot slot, ImageReader reader) {
        if (slot.reader != reader || slot.displayId == Display.INVALID_DISPLAY) return;
        Image latest = reader.acquireLatestImage();
        if (latest == null) return;
        if (slot.waiting != null) slot.waiting.close();
        slot.waiting = latest;
        if (slot.scheduled) return;
        long interval = 1_000_000_000L / slot.fps;
        // A frame can arrive slightly before its slot. Dropping it would halve the rate.
        long wait = slot.nextFrame - interval / 4 - System.nanoTime();
        if (wait <= 0) {
            copyFrame(slot, interval);
            return;
        }
        // Keep the newest early frame. It may be the last one before the app goes still.
        slot.scheduled = true;
        ui.postDelayed(() -> {
            slot.scheduled = false;
            if (slot.reader == reader && slot.waiting != null) copyFrame(slot, interval);
        }, (wait + 999_999) / 1_000_000);
    }

    private void copyFrame(Slot slot, long interval) {
        long now = System.nanoTime();
        // Count from the slot, not from the frame, so small delays do not add up.
        slot.nextFrame = (now - slot.nextFrame < interval ? slot.nextFrame : now) + interval;
        try (Image image = slot.waiting) {
            slot.waiting = null;
            Image.Plane plane = image.getPlanes()[0];
            if (plane.getPixelStride() != 4) return;
            ByteBuffer source = plane.getBuffer();
            int start = source.position();
            int stride = plane.getRowStride();
            int line = slot.width * 4;
            if ((long) start + (slot.height - 1L) * stride + line > source.limit()) return;
            byte[] pixels = new byte[line * slot.height];
            for (int row = 0; row < slot.height; row++) {
                source.position(start + row * stride);
                source.get(pixels, row * line, line);
            }
            slot.frame.set(pixels);
            // An app that stays still sends no other frame for output that starts later.
            slot.outputPixels = pixels;
            FrameView view = output;
            if (view != null) view.sourceChanged();
        }
    }

    private static void configure(Presentation presentation) {
        Window window = presentation.getWindow();
        if (window != null) {
            window.addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN | WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
    }

    private static final class Frame {
        final byte[] pixels;
        final int width;
        final int height;

        final int[] panelIds;
        final float[] corners;
        final long receivedAt = SystemClock.uptimeMillis();

        Frame(byte[] pixels, int width, int height, int[] panelIds, float[] corners) {
            this.pixels = pixels;
            this.width = width;
            this.height = height;
            this.panelIds = panelIds;
            this.corners = corners;
        }
    }

    private static final class PanelBitmap {
        final Bitmap bitmap;
        byte[] pixels;

        PanelBitmap(int width, int height) {
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
        }
    }

    private final class FrameView extends View {
        private static final long SCENE_TIMEOUT_MS = 350;
        private final AtomicReference<Frame> latest = new AtomicReference<>();
        private final Paint paint = new Paint(Paint.FILTER_BITMAP_FLAG);
        private final RectF destination = new RectF();
        private final Matrix transform = new Matrix();
        private final float[] sourceQuad = new float[8];
        private final float[] targetQuad = new float[8];
        private final ExternalInputQueue inputEvents = new ExternalInputQueue();
        private final java.util.Map<Integer, PanelBitmap> panelBitmaps = new java.util.HashMap<>();
        private Bitmap bitmap;
        private int[] panelIds = new int[0];
        private float[] corners = new float[0];
        private long sceneReceivedAt;
        private boolean primaryDown;

        FrameView(Context context) {
            super(context);
            setFocusableInTouchMode(true);
        }

        int[] drainInput() {
            return inputEvents.drain();
        }

        private boolean pointer(MotionEvent event, int type, int button, int value) {
            if (!event.isFromSource(InputDevice.SOURCE_MOUSE) || destination.isEmpty()) return false;
            int x = Math.round((event.getX() - destination.left) * 10000 / destination.width());
            int y = Math.round((event.getY() - destination.top) * 10000 / destination.height());
            inputEvents.add(new int[] {type, x, y, button, value});
            return true;
        }

        @Override public boolean onHoverEvent(MotionEvent event) {
            if (event.getActionMasked() == MotionEvent.ACTION_HOVER_MOVE && pointer(event, 0, 0, 0)) return true;
            return super.onHoverEvent(event);
        }

        @Override public boolean onTouchEvent(MotionEvent event) {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    if (event.isFromSource(InputDevice.SOURCE_MOUSE)) {
                        if ((event.getButtonState() & MotionEvent.BUTTON_PRIMARY) != 0) primaryButton(event, true);
                        return true;
                    }
                    break;
                case MotionEvent.ACTION_UP:
                    if (primaryButton(event, false)) return true;
                    break;
                case MotionEvent.ACTION_MOVE:
                    return pointer(event, 0, 0, 0) || super.onTouchEvent(event);
                case MotionEvent.ACTION_CANCEL:
                    if (event.isFromSource(InputDevice.SOURCE_MOUSE)) {
                        cancelPointer();
                        return true;
                    }
                    break;
            }
            return super.onTouchEvent(event);
        }

        private void cancelPointer() {
            primaryDown = false;
            inputEvents.add(new int[] {4, 0, 0, 0, 0});
        }

        @Override public void onWindowFocusChanged(boolean hasWindowFocus) {
            super.onWindowFocusChanged(hasWindowFocus);
            if (!hasWindowFocus) cancelPointer();
        }

        private boolean primaryButton(MotionEvent event, boolean down) {
            if (!event.isFromSource(InputDevice.SOURCE_MOUSE)) return false;
            if (primaryDown != down && pointer(event, 1, 1, down ? 1 : 0)) primaryDown = down;
            return true;
        }

        @Override public boolean onGenericMotionEvent(MotionEvent event) {
            int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_SCROLL) {
                float amount = event.getAxisValue(MotionEvent.AXIS_VSCROLL);
                if (amount != 0 && pointer(event, 2, 0, amount > 0 ? 1 : -1)) return true;
            } else if (action == MotionEvent.ACTION_BUTTON_PRESS || action == MotionEvent.ACTION_BUTTON_RELEASE) {
                int button = event.getActionButton();
                if (button == MotionEvent.BUTTON_TERTIARY) button = 3;
                if (button == MotionEvent.BUTTON_PRIMARY && primaryButton(event, action == MotionEvent.ACTION_BUTTON_PRESS)) {
                    return true;
                }
                if ((button == 2 || button == 3)
                        && pointer(event, 1, button, action == MotionEvent.ACTION_BUTTON_PRESS ? 1 : 0)) return true;
            }
            return super.onGenericMotionEvent(event);
        }

        @Override public boolean onKeyDown(int keyCode, KeyEvent event) {
            if (!PanelKeys.supported(keyCode)) return super.onKeyDown(keyCode, event);
            int character = event.getUnicodeChar();
            int modifiers = event.getMetaState();
            // AltGr also counts as Alt. Once it has chosen a character, it is no shortcut.
            if (character > 0 && (modifiers & KeyEvent.META_ALT_RIGHT_ON) != 0) modifiers &= ~KeyEvent.META_ALT_MASK;
            inputEvents.add(new int[] {3, keyCode, character, modifiers, event.getRepeatCount()});
            return true;
        }

        void submit(Frame frame) {
            latest.set(frame);
            postInvalidateOnAnimation();
        }

        void sourceChanged() {
            if (panelIds.length > 0 && SystemClock.uptimeMillis() - sceneReceivedAt >= SCENE_TIMEOUT_MS) {
                postInvalidateOnAnimation();
            }
        }

        @Override protected void onDraw(Canvas canvas) {
            canvas.drawColor(Color.BLACK);
            Frame frame = latest.getAndSet(null);
            if (frame != null) {
                sceneReceivedAt = frame.receivedAt;
                panelIds = frame.panelIds;
                corners = frame.corners;
                panelBitmaps.clear();
                if (bitmap == null || bitmap.getWidth() != frame.width || bitmap.getHeight() != frame.height) {
                    bitmap = Bitmap.createBitmap(frame.width, frame.height, Bitmap.Config.ARGB_8888);
                }
                bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(frame.pixels));
            }
            if (bitmap == null) return;
            float scale = Math.min((float) getWidth() / bitmap.getWidth(), (float) getHeight() / bitmap.getHeight());
            float width = bitmap.getWidth() * scale;
            float height = bitmap.getHeight() * scale;
            float x = (getWidth() - width) / 2;
            float y = (getHeight() - height) / 2;
            destination.set(x, y, x + width, y + height);
            if (panelIds.length > 0 && SystemClock.uptimeMillis() - sceneReceivedAt >= SCENE_TIMEOUT_MS) {
                drawLivePanels(canvas);
            } else {
                canvas.drawBitmap(bitmap, null, destination, paint);
            }
        }

        // ImageReader callbacks keep arriving on the Android UI thread when Godot's phone surface pauses.
        private void drawLivePanels(Canvas canvas) {
            canvas.save();
            canvas.clipRect(destination);
            canvas.drawColor(Color.rgb(7, 9, 13));
            for (int i = 0; i < panelIds.length; i++) {
                int id = panelIds[i];
                Slot slot = slots.get(id);
                if (slot == null || slot.outputPixels == null || slot.displayId == Display.INVALID_DISPLAY) {
                    panelBitmaps.remove(id);
                    continue;
                }
                PanelBitmap panel = panelBitmaps.get(id);
                if (panel == null || panel.bitmap.getWidth() != slot.width || panel.bitmap.getHeight() != slot.height) {
                    panel = new PanelBitmap(slot.width, slot.height);
                    panelBitmaps.put(id, panel);
                }
                if (panel.pixels != slot.outputPixels) {
                    panel.pixels = slot.outputPixels;
                    panel.bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(panel.pixels));
                }
                sourceQuad[2] = sourceQuad[4] = slot.width;
                sourceQuad[5] = sourceQuad[7] = slot.height;
                for (int j = 0; j < 8; j += 2) {
                    targetQuad[j] = destination.left + corners[i * 8 + j] * destination.width();
                    targetQuad[j + 1] = destination.top + corners[i * 8 + j + 1] * destination.height();
                }
                if (transform.setPolyToPoly(sourceQuad, 0, targetQuad, 0, 4)) {
                    canvas.drawBitmap(panel.bitmap, transform, paint);
                }
            }
            canvas.restore();
        }
    }
}
