# Android handset display power

## What happened on Android 13

The tester’s Samsung showed a black external display when the phone went to sleep. On lock, the glasses showed the same lock screen as DeX. RayLiminal’s background renderer can draw arriving app frames when Godot pauses. It still needs Android to keep the external presentation visible and the app displays producing frames. Android’s window manager handles lock-screen visibility on each display. [AOSP KeyguardController](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/services/core/java/com/android/server/wm/KeyguardController.java)

The target feature is **turn off the handset panel** during an unlocked RayLiminal session. A normal device lock keeps its normal behavior.

## Options by Android version

| Android | Candidate | Evidence and limits |
| --- | --- | --- |
| 13 (API 33) | Use the existing Shizuku shell service to request `SurfaceControl` display power off for the handset’s physical display token. | Android 13 AOSP provides physical display ID and token lookup and the power-mode call. The APIs are hidden and the handset-only path was confirmed on one Samsung Android 13 phone. Resolve the default logical display to its physical display address before changing power. Android 13’s `getInternalDisplayToken()` selects the first physical ID, so its name alone is insufficient to validate the target. [AOSP SurfaceControl](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-13.0.0_r1/core/java/android/view/SurfaceControl.java) [AOSP DisplayAddress](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-13.0.0_r1/core/java/android/view/DisplayAddress.java) |
| 14 (API 34) | Resolve the same handset display, then use the device’s supported token lookup with the existing shell service. | AOSP moved physical display token lookup to `DisplayControl`. scrcpy handles builds that retain the older methods and has a separate system-library loader for `DisplayControl`. Test whether that branch is available inside the Shizuku user-service process before relying on it. [AOSP DisplayControl](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-14.0.0_r1/services/core/java/com/android/server/display/DisplayControl.java) [scrcpy DisplayControl wrapper](https://github.com/Genymobile/scrcpy/blob/master/server/src/main/java/com/genymobile/scrcpy/wrappers/DisplayControl.java) |
| 15 and newer | Probe `cmd display help` and test `adb shell cmd display power-off 0` from an existing ADB connection with the phone unlocked. | Android 15 AOSP includes `power-on 0` to restore the display. Current AOSP lists `power-reset 0` to restore the system-managed state. Use the command listed by that device. scrcpy documents the command but disables its Android 15 display-power API path because its behavior caused problems. Treat it as a device-specific probe. [scrcpy screen-off documentation](https://github.com/Genymobile/scrcpy/blob/master/doc/device.md#turn-screen-off) [Android 15 shell commands](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-15.0.0_r1/services/core/java/com/android/server/display/DisplayManagerShellCommand.java) [Current AOSP shell commands](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/services/core/java/com/android/server/display/DisplayManagerShellCommand.java) [scrcpy issue #5530](https://github.com/Genymobile/scrcpy/issues/5530) |

scrcpy’s standard screen-off path changes power mode for **all physical displays** on most recent versions of Android. It demonstrates that shell-side display power control exists, but it can also affect the wired glasses. A RayLiminal button should act on a verified handset panel only. [scrcpy display power implementation](https://github.com/Genymobile/scrcpy/blob/master/server/src/main/java/com/genymobile/scrcpy/device/Device.java#L123-L165)

A public-API fallback is a dark phone trackpad with per-window minimum brightness. The phone display remains powered and usable as a trackpad. This option can work without a shell display-power API. [Android window brightness](https://developer.android.com/reference/android/view/WindowManager.LayoutParams#screenBrightness)

## What to verify on the phone

- Start wired output with a moving, unprotected app frame and keep the phone unlocked.
- Resolve the handset’s physical display and the glasses display separately. Cancel the panel-off action if the handset identity is ambiguous.
- Turn off the handset panel through the version-specific power method. Check that the glasses stay lit, the app frames advance, and the behavior survives the usual screen timeout.
- Check the Side button, output stop, and cable disconnect as recovery paths. Restore a power change made by RayLiminal when the session ends.
- Lock the phone separately and confirm the system lock screen remains in control. Record the phone model, One UI version, command or API result, and whether the glasses stayed active.

## Android 13 trackpad controls

With wired output active and Shizuku connected, open **Trackpad → Phone screen off** while the phone is unlocked. Use **Phone screen on** to restore the display. If you lose track of the button, cycle the phone screen off and back on with the Side button. Stopping output or unplugging the glasses requests restoration if RayLiminal blanked the panel. The Shizuku service also restores it during orderly shutdown.

RayLiminal checks that the default display has an internal physical address and the selected output has a different external physical address. Android 13’s power call returns no hardware status, so a successful request still needs visual verification on the handset and glasses.

On the tested Samsung phone, the glasses stayed active and the phone trackpad remained usable with the panel off. Both the trackpad’s **Phone screen on** button and cycling the Side button restored the phone display. Other models and Android versions still need hardware verification.
