package io.github.rikkachunibyo.rayliminal;
import android.view.Surface;

interface IPanelService {
    int createPanel(int index, in Surface surface, int width, int height, int fps, int layout) = 1;
    void releasePanel(int index, int displayId) = 2;
    String[] launch(int index, int displayId, String packageName) = 3;
    String touch(int index, int displayId, int x, int y, int endX, int endY, int duration) = 4;
    String key(int index, int displayId, int keyCode, int modifiers) = 5;
    String typeText(int index, int displayId, String text, boolean enter) = 6;
    String setPhonePanelBlanked(boolean blank, int outputDisplayId) = 7;
    void resizePanel(int index, int displayId, in Surface surface, int width, int height) = 8;
    String scroll(int index, int displayId, int x, int y, int steps) = 9;
    void destroy() = 16777114;
}
