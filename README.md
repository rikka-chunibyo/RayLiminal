# RayLiminal

[简体中文](README.zh-CN.md)

RayLiminal is a 3DoF workspace for screens and apps, built with Godot 4.5. It also runs without glasses. Without tracking the view stays still. It is a separate project from the RayNeoPlus browser workbench.

<img width="1920" height="1080" alt="image" src="https://github.com/user-attachments/assets/d48eb02f-23d7-43e8-bfa8-bea88d40b5a1" />

## Run

Import `project.godot` in Godot 4.5 and press F6 from the main scene or F5 from any scene. From the RayLiminal project directory you can also run:

```sh
godot --path .
```

Choose a display and select **Present 3D scene**. Add a screen from the workspace toolbar, or open an app on Android. Use **Window tools** to save or load named workspaces, set spacing, or reset the layout. The main window has the display selection, tracking, and preview under **Workspace**, and resolution, shortcuts, language, and updates under **Settings**. A list at the top of **Workspace** shows what is still missing before you put the glasses on, with a button for each step where one helps. It goes away when all is ready. **Settings → Check for updates** looks for a newer release on GitHub and shows what changed. On Linux, **Update now** in that popup downloads the release, compares its checksum, replaces the installed version, and restarts RayLiminal. A folder named after its version, such as `RayLiminal-1.0`, is replaced by one for the new version, and links beside it follow. Any other folder keeps its name. RayLiminal only contacts GitHub when you press it. On Linux and Android, turn on **Show preview** to see the same workspace without its toolbar. Drag the preview with a mouse or finger to pan both views while glasses tracking is off.

## Android external display

Connect the glasses or monitor and select it under **Workspace → Choose display**. Start Shizuku in ADB mode to open installed apps from the glasses toolbar. RayLiminal connects automatically once permission is granted. The phone asks for permission the first time you open the app launcher. The phone’s **Trackpad** opens fullscreen in portrait. **Rotate** switches between portrait and landscape. **App** and **Layout** switch between using and arranging windows. **Open app**, **Recenter**, and **Window tools** are also available from the phone. Closing a RayLiminal screen closes the Android tasks on that virtual display.

In the glasses launcher, use **Settings** next to an app to choose **Standard**, **Resizable window**, or **Compact phone layout**. RayLiminal remembers the choice for that app and applies it the next time it opens on a new screen. Compact uses a portrait display about 420 dp wide. On a screen where Android accepted resizable mode, use **Window tools → Open app on this screen** to launch another app alongside it. Additional apps share that virtual display for the current session.

Pair a Bluetooth mouse and keyboard in Android settings, or connect USB peripherals through a compatible hub. With the external workspace active, the mouse moves the workspace cursor, the wheel scrolls, and keyboard input goes to the selected app. The phone trackpad also has **Send text** to insert a draft and **Enter** to insert it and press Enter. **Enter** works with an empty draft. If an app renders poorly in landscape, select its screen and use **Window tools → Turn to portrait**.

On Android 13, with wired output active and Shizuku connected, choose **Phone screen off** in the trackpad. You can continue using the trackpad with the phone panel dark. Tap **Phone screen on** to restore it, or use the Side button to cycle the phone screen off and back on. This was tested on a Samsung phone running Android 13. [Display power notes](docs/android-display-power.md)

External output starts a foreground service to retain the session. When Android pauses Godot’s phone window, the external display draws incoming app frames in their last visible positions. Head tracking and layout updates resume with the Godot scene. Live output depends on the phone keeping the external display and app surfaces active.

## Linux screens

Open **Setup → Install required components** and approve any system prompts. On KDE, **Setup → Create Shortcut** adds RayLiminal to the app launcher, unless a launcher for it is already there. **Remove Shortcut** removes that entry. If an update leaves the shortcut pointing to a deleted version, open the new version once to repair it. With a link beside the app folder, such as `RayLiminal` → `RayLiminal-1.0`, the shortcut uses the link. Then open **Workspace**, select the glasses or external display, and click **Present 3D scene**.

In the glasses toolbar, choose **Add screen**. It appears as an empty window that works like a monitor. Add as many as you need. **Remove screen** or the x in the title bar takes one away.

**On Plasma Wayland** a screen is a virtual monitor of your desktop session. Move the mouse onto it and open apps with KDE's own launcher, or move windows there as you would between real monitors. The launcher and new windows open on the screen you are using. The toolbar acts on the screen you last interacted with. On Plasma, **Meta** opens the KDE launcher on that screen while the glasses toolbar has focus. **Meta+Shift+G** returns the keyboard, mouse, and launcher to the desktop. KDE's display layout follows the screens in the glasses. Screens beside or above each other become neighbours in KDE too, so you can drag windows between them. Your real monitors keep their places. If you remove a screen, its windows go back to your desktop and the apps keep running. Moving the mouse between screens and the toolbar needs the **RayLiminal Spatial Pointer** KWin effect. If one screen is slow or stops updating, open its title-bar menu and choose **Restart capture** to reconnect the picture while keeping the monitor and its apps open. KDE asks once for pointer and keyboard permission. The glasses toolbar tells you before the question opens on your desktop. Allow it and leave the checkbox selected. RayLiminal then reuses that permission after restarts. RayLiminal uses a stable helper identity for each virtual screen across launches. For prompt-free screen creation, open **Setup → Screen permissions** in the main app and grant access once. This uses KDE’s documented per-app pre-authorization. Revoke it from the same menu. On Plasma 6.6 it also asks once for the second screen, once for the third and so on, because KDE can only tell the screens apart if each has its own app name. For that, RayLiminal puts small hidden files such as `RayLiminal2.desktop` in `~/.local/share/applications`.

**On other desktops** a screen is a private X11 display with its own small window manager. RayLiminal's launcher opens the apps on it, because the desktop's launcher cannot reach it. The launcher opens with each new screen. Later, use **Window tools → Open app** to put another app on the same screen and **Window tools → Switch app** to go through its apps. Windows already open on your desktop cannot move there, and the apps on a screen close when you remove it.

To change one screen, click it and open **Window tools → Screen resolution** in the glasses. The workspace saves that choice. Android and RayLiminal-managed Windows virtual screens resize in place. On Windows, the menu lists the available presets in the current orientation. A monitor captured through **Capture existing display** keeps its Windows display mode, and the setting caps the captured picture. On Linux the result can depend on the source resolution, including on Xvfb and older Plasma versions.

**Window tools → Workspace** offers **Share entire monitor** and **Share desktop window** through the system portal. These are view-only.


### Plasma spatial pointer

On Plasma Wayland, **Setup → Install required components** installs a matching bundled pointer effect or builds it against the locally installed KWin development packages. KWin requires a pointer plugin for its exact version. On startup after a KWin or RayLiminal update, RayLiminal offers to update an outdated pointer. KWin keeps running the old code if it was already loaded, so the main window asks you to log out and back in, and says what does not work before that. You can also rebuild from Setup. To build it manually:

```sh
cmake -S linux_bridge/kwin_effect -B build/kwin-pointer
cmake --build build/kwin-pointer -j2
```

Install `rayliminal-pointer.so` into the Qt plugin directory under `kwin/effects/plugins`, then enable **RayLiminal Spatial Pointer** in KDE System Settings → Desktop Effects. Reopen RayLiminal's target display after enabling it.

The effect keeps a workspace cursor, maps its position into the projected panel under it and uses KWin's own pointer and focus delivery. Windows and files you drag cross to the screen under the pointer. Other drags stay with the starting panel until button release. It stops routing when the presentation closes or its state expires.

## Controls in the glasses

RayLiminal's launcher is **Open app** in the toolbar on Android, and in **Window tools** on Linux desktops other than Plasma. Type to search, use the arrow keys to move, and press Enter to open the marked app. Apps you used recently come first. On Android, use **Pin** to keep an app above recents, or **Unpin** to remove it from favorites. Window title bars let you select, move, maximize, restore, or close a window. Drag the lower-right handle to resize. The round button in the title bar, or **Window tools → Follow my head**, keeps one window in view. It rests while you look around it and glides after you when you turn further. Drag it to choose its spot in view. Turn it off the same way and it stays where you see it. On Android, Plasma, and RayLiminal-managed Windows screens, a button beside it turns the screen to portrait and back. The apps on them then lay themselves out for the tall screen. Workspaces remember this. The desktop manager handles display selection, capture quality, setup, tracking, and language. Use **Settings → Workspace shortcuts** to remap the workspace layout, recenter, maximize, open, and hide actions. Plasma manages its global shortcuts in KDE System Settings. Capture defaults to **1920 × 1080 at 60 FPS**. You can also choose 20, 30 or 120 FPS. Plasma runs its virtual monitors at 60 Hz, so screens there stay at 60. A shared monitor or window can reach 120. On Android, 120 needs Android 14 and a phone screen running at 120 Hz. The main app sets the default resolution and frame rate for new screens. A saved external output can reopen when it reconnects. Open **Window tools → Workspace** for saved workspaces, spacing, and layout reset. Workspace profiles save the windows and their places. Screens load empty. Workspaces from older versions get a screen for each app window.

- On Linux, move the mouse onto the glasses output. In **App** mode, clicks, scrolling, and typing go to the focused window. In **Layout** mode, left-drag moves a panel, right-drag rotates it, the wheel resizes it, and Shift + wheel adjusts distance. F2 switches modes and F3 recenters.
- On Plasma, **Meta+Shift+G** switches keyboard and mouse between the glasses and the desktop. All windows stay open. A bar in the glasses view shows when they are on the desktop, and a click into that view also brings them back. If no screen is open, move the mouse out of the glasses screen yourself. You can change the key in System Settings → Keyboard → Shortcuts, under KWin. **Meta+Shift+Backspace** removes all screens and leaves the apps running.
- On Linux, **Meta+Shift+X** closes the glasses view. Escape goes to the app on the screen. On Plasma you can change the shortcut in the same place as Meta+Shift+G. You can also close the view in the main window with **Workspace → Stop output**.
- On Plasma, these keys also work while an app has the keyboard: **Meta+Shift+C** recenters, **Meta+Shift+M** maximizes or restores the screen in use, **Meta+Shift+F** lets it follow your head or stay, and **Meta+Shift+H** hides or shows everything. Change them in System Settings → Keyboard → Shortcuts, under KWin. If another program already uses one of them, it has no key until you choose one there.
- If you unplug the glasses on Plasma, the view closes and keyboard and mouse go to the desktop. Your screens and their windows stay. When the glasses are back, also on another port, the view opens again by itself. Close it with Meta+Shift+X, also while they are unplugged, and it stays closed.
- On Windows, these work while another app has the keyboard, as long as the glasses view is open: **Ctrl+Alt+Shift+R** recenters, **Ctrl+Alt+Shift+M** maximizes or restores, **Ctrl+Alt+Shift+F** lets the selected screen follow your head or stay, and **Ctrl+Alt+Shift+H** hides or shows everything. If another program already uses one of them, RayLiminal says so in the glasses and the others keep working.
- On Android, tap **Trackpad** on the phone after starting external output. Swipe to move the cursor and tap to click. Two-finger swipes scroll in App mode and pinches resize panels in Layout mode. Hold one finger to drag. In Layout mode, tap with two fingers to start rotating the selected panel, then tap again to release it. Use the trackpad’s text field or Back button as needed. Android and Shizuku permission prompts use the phone screen.

To see the room, press F9 or choose **Window tools → Hide everything**. The glasses go black, which they show as see-through, and your apps keep running. A click, F9, or Escape brings everything back as it was. Until then, nothing you type reaches an app. On Plasma, where apps get the keyboard directly, use **Meta+Shift+H**. On Windows, **Ctrl+Alt+Shift+H** also works while another program has the keyboard. VR headsets do not have this.

**Window tools → Workspace → Show clock** puts the time beside the toolbar, and the battery level where Linux or Android reports one.

Open **Window tools → Workspace → Show performance** on the spatial display or in VR. The overlay shows workspace render FPS, the configured capture target, and the rate of new frames RayLiminal receives for each screen. A still screen may report 0 FPS when the capture backend skips duplicate frames. Hide the overlay from the same menu.

## Windows screens

For virtual screens, open **Setup → Install virtual display driver** in RayLiminal’s Windows manager and approve the Windows administrator prompt. This downloads and checks a pinned signed [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver) package. A new installation provisions four virtual outputs. RayLiminal temporarily activates a spare output for **Add screen** and disconnects that output when you remove its screen or exit. If you already have the driver installed, RayLiminal uses its existing configuration and can capture an unused active virtual display when no inactive one is available.

Open **Workspace**, select the physical display for the workspace, and click **Present 3D scene**, or enter VR. To use an existing monitor, choose **Window tools → Workspace → Capture existing display**. With no driver installed, **Add screen** opens the existing display list directly. All screens use your Windows desktop session, so you can move apps between them. Some apps require native desktop focus for shortcuts, title-bar movement, or raw input.

If RayLiminal was ended in Task Manager and a virtual screen stayed on, start RayLiminal again to turn it off.

## RayNeo GT / GT Max head tracking

Linux, Android, and Windows read raw IMU reports directly over USB and use RayLiminal's shared tracking code. Plug in the glasses over USB-C, close other glasses-control apps, and enable **Glasses tracking**. When the status shows a live pose, face forward and click **Recenter** or press F3. The preview and external 3D output use the same orientation. The view holds the last pose if tracking stops and recenters when valid data resumes.

### USB access

On Linux, if the status shows that USB permission was denied, click **Allow glasses tracking** beside it and approve the system prompt. Then unplug the glasses and reconnect them.

On Android, approve the system USB permission prompt. Tracking uses Android USB host access independently of Shizuku. On Windows, keep `rayliminal-tracking.exe` beside `RayLiminal.exe`. The helper opens the GT-series control interface through the Windows HID driver.

The USB adapters handle device access and start or stop the IMU stream. `tracking/rayneo_imu.gd` owns packet framing, board identification, tick timing, axis conversion and gravity-aided gyro fusion. The current filter corrects pitch and roll against gravity and can drift in yaw. Hardware checks still needed include the GT Max HID report access on Linux and Windows, Android USB access while video is active, axis signs, drift, and reconnect on all three platforms.

Protocol references include the MIT-licensed [RayNeo USB SDK](https://github.com/wheaney/RayNeo-Air-3S-Pro-OpenVR), [DroidDeck's Android USB implementation notes](https://github.com/Droid-Deck/DroidDeck/blob/main/docs/third-party/rayneo/README.md), and [XR Linux Driver's model and axis mappings](https://github.com/wheaney/XRLinuxDriver/blob/main/src/devices/rayneo.c). The native adapters and shared filter are implemented in RayLiminal.

## Native VR mode

On Linux or Windows, connect the headset to your OpenXR runtime. For WiVRn, connect to the server before starting RayLiminal. Use **Enter VR** to show the workspace in the headset while keeping the desktop controls available. In Compatibility mode, **Enter VR** asks before restarting with the Mobile renderer. Restarting restores the saved layout. Saved app windows are reopened as the workspace becomes available. The headset toolbar accepts desktop mouse input or a controller trigger and includes a virtual keyboard under **Window tools**. **Exit VR** stops headset rendering and leaves the desktop workspace open.

From the Linux package:

```sh
./RayLiminal.x86_64 --rendering-method mobile --xr-mode on -- --vr
```

From source, run `godot --path . --rendering-method mobile --xr-mode on -- --vr`. Hold A or X for about 0.7 seconds, use the headset’s recenter action, or click **Recenter** to reset yaw. VR cancels head translation and keeps the headset’s stereo eye spacing. On Quest with WiVRn, hold the right Oculus or Meta button to request the headset’s own recenter. RayLiminal uses OpenXR’s local tracking space so it can follow that recenter event.

## Interface language

Use the language selector in the main window to switch between English and 简体中文 (Simplified Chinese). The system option follows your OS language and the app saves your selection locally. Native dialogs and diagnostic details from other programs follow their own language settings.

Chinese interface glyphs are bundled as RayLiminal Sans SC, a subset of [Noto Sans CJK SC](https://github.com/notofonts/noto-cjk/tree/main/Sans/OTF/SimplifiedChinese) under the [SIL Open Font License](assets/OFL-RayLiminalSansSC.txt). Update the bundled subset when adding translated characters outside its coverage.

## Timing notes

RayNeo specifies [120 Hz in 2D and 60 Hz in 3D](https://www.rayneo.com/blogs/news/rayneo-gt-max-refresh-rate-ppd-explained) for panel refresh. The GT Max USB IMU delivery rate and latency are unverified. [RayNeo Spatial reports about 118 Hz](https://github.com/william2535/ray-neo-fix/releases) for the Air 4 Pro on one setup.

## How it fits together

- `ui/` contains the main scene and controls.
- `spatial/` contains the 3D workspace and demo panels.
- `displays/` contains platform display adapters and the separate output window.
- `tracking/` contains shared USB report parsing and IMU fusion.

`spatial/spatial_workspace.gd` owns the panel placement, perspective camera, and hit testing. It accepts textures and a quaternion in Godot coordinates. Rendering can respond to new head orientation while reusing the same panel textures. `ui/main.gd` supplies the head pose and panel sources. Godot presents the resulting image in the app's window.

The Godot renderer is shared across platforms. Android has a virtual display and external presentation bridge. Linux has virtual monitors on Plasma and private X11 displays elsewhere. Linux, Android, and Windows use their native USB transports with shared pose processing. Glasses controls and firmware features still need native integrations.

## Tests

```sh
GODOT_BIN=/path/to/godot tests/run.sh
```

With `xvfb-run` installed, this also checks that the rendered preview contains a panel. The smoke check covers panel selection from head poses, a still view without tracking, recentering, showing a picture, restoring the demo texture, and editing and reloading a transformed panel.

## Releases

GitHub tests and builds every push. The packages of each run are on its page under **Actions**. To publish a release:

1. Set `config/version` in `project.godot`, and add a section with the same number to `CHANGELOG.md`. It becomes the release notes, which the app also shows before an update.
2. Commit, then push a tag with that number, such as `git tag v1.2.3 && git push origin main v1.2.3`.

The release appears once the tests pass and both packages have started. It contains the Linux and Windows packages and their checksums. The pointer in the Linux package is built for the KWin version that Kubuntu 26.04 has at that time. The Android app is not part of it.

## Build the test packages

Use Godot 4.5.1 and its matching export templates. For the bridge-enabled APK, configure the Android SDK, JDK 17 and debug keystore in Godot. Set `ANDROID_SDK_ROOT` and `JAVA_HOME` in the shell. Install the matching Godot Android build template, Android SDK Platform 35, Build Tools 35.0.0 and NDK 28.1.13356709. The script adds the native bridge, the Shizuku provider and its pinned libraries to the generated Gradle project, then exports the debug-signed ARM64 APK. The Windows script requires a MinGW-w64 x86-64 C++ toolchain with C++20 support. Distribute the three executables and `install-vdd.ps1` together.

```sh
mkdir -p dist
# Use the godot-4.5-stable tag of godot-cpp and install CMake, EGL and GLES development packages.
GODOT_CPP_DIR=/path/to/godot-cpp ./linux_bridge/build.sh
./windows_bridge/build.sh
./android_bridge/build-apk.sh
```
