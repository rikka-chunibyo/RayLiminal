package io.github.rikkachunibyo.rayliminal;

import android.os.Build;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

final class PanelKeys {
    private static final int INJECT_WAIT_FOR_RESULT = 1;
    private static final int MODIFIERS = KeyEvent.META_SHIFT_ON | KeyEvent.META_ALT_ON
            | KeyEvent.META_CTRL_ON | KeyEvent.META_META_ON;
    private Object manager;
    private Method setDisplay;
    private Method inject;

    static boolean supported(int code) {
        return (code >= KeyEvent.KEYCODE_A && code <= KeyEvent.KEYCODE_Z)
                || (code >= KeyEvent.KEYCODE_0 && code <= KeyEvent.KEYCODE_9)
                || (code >= KeyEvent.KEYCODE_DPAD_UP && code <= KeyEvent.KEYCODE_DPAD_RIGHT)
                || (code >= KeyEvent.KEYCODE_F1 && code <= KeyEvent.KEYCODE_F12)
                || (code >= KeyEvent.KEYCODE_NUMPAD_0 && code <= KeyEvent.KEYCODE_NUMPAD_ENTER)
                || (code >= KeyEvent.KEYCODE_GRAVE && code <= KeyEvent.KEYCODE_SLASH)
                || code == KeyEvent.KEYCODE_COMMA || code == KeyEvent.KEYCODE_PERIOD
                || code == KeyEvent.KEYCODE_BACK || code == KeyEvent.KEYCODE_ENTER
                || code == KeyEvent.KEYCODE_SPACE || code == KeyEvent.KEYCODE_TAB
                || code == KeyEvent.KEYCODE_ESCAPE || code == KeyEvent.KEYCODE_DEL
                || code == KeyEvent.KEYCODE_FORWARD_DEL || code == KeyEvent.KEYCODE_INSERT
                || code == KeyEvent.KEYCODE_MOVE_HOME || code == KeyEvent.KEYCODE_MOVE_END
                || code == KeyEvent.KEYCODE_PAGE_UP || code == KeyEvent.KEYCODE_PAGE_DOWN;
    }

    void press(int displayId, int code, int modifiers) throws ReflectiveOperationException {
        prepare();
        long now = SystemClock.uptimeMillis();
        KeyEvent down = new KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0,
                modifiers & MODIFIERS, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD);
        send(displayId, down);
        send(displayId, KeyEvent.changeAction(down, KeyEvent.ACTION_UP));
    }

    static boolean canType(String text) {
        return text.isEmpty()
                || KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD).getEvents(text.toCharArray()) != null;
    }

    boolean text(int displayId, String text) throws ReflectiveOperationException {
        KeyEvent[] events = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD).getEvents(text.toCharArray());
        if (events == null) return false;
        prepare();
        for (KeyEvent event : events) send(displayId, event);
        return true;
    }

    void tap(int displayId, int x, int y) throws ReflectiveOperationException {
        prepare();
        long now = SystemClock.uptimeMillis();
        for (int action : new int[] {MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP}) {
            MotionEvent event = MotionEvent.obtain(now, SystemClock.uptimeMillis(), action, x, y, 0);
            event.setSource(InputDevice.SOURCE_TOUCHSCREEN);
            try {
                send(displayId, event);
            } finally {
                event.recycle();
            }
        }
    }

    void scroll(int displayId, int x, int y, int steps) throws ReflectiveOperationException {
        prepare();
        var pointer = new MotionEvent.PointerProperties();
        pointer.id = 0;
        pointer.toolType = MotionEvent.TOOL_TYPE_MOUSE;
        var position = new MotionEvent.PointerCoords();
        position.x = x;
        position.y = y;
        position.setAxisValue(MotionEvent.AXIS_VSCROLL, steps);
        long now = SystemClock.uptimeMillis();
        MotionEvent event = MotionEvent.obtain(now, now, MotionEvent.ACTION_SCROLL, 1,
                new MotionEvent.PointerProperties[] {pointer}, new MotionEvent.PointerCoords[] {position},
                0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_MOUSE, 0);
        try {
            send(displayId, event);
        } finally {
            event.recycle();
        }
    }

    private void prepare() throws ReflectiveOperationException {
        if (manager != null) return;
        String type = Build.VERSION.SDK_INT >= 34 ? "InputManagerGlobal" : "InputManager";
        Class<?> cls = Class.forName("android.hardware.input." + type);
        Method display = InputEvent.class.getMethod("setDisplayId", int.class);
        Method injectEvent = cls.getMethod("injectInputEvent", InputEvent.class, int.class);
        Object instance = cls.getMethod("getInstance").invoke(null);
        setDisplay = display;
        inject = injectEvent;
        manager = instance;
    }

    private void send(int displayId, InputEvent event) throws ReflectiveOperationException {
        setDisplay.invoke(event, displayId);
        if (!(boolean) inject.invoke(manager, event, INJECT_WAIT_FOR_RESULT)) {
            throw new IllegalStateException("Android rejected input on the virtual display.");
        }
    }

    static String failure(Exception error) {
        Throwable cause = error instanceof InvocationTargetException && error.getCause() != null
                ? error.getCause() : error;
        return cause.getMessage() == null ? cause.getClass().getSimpleName() : cause.getMessage();
    }
}
