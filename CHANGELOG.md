# Changelog

Each release takes its notes from here. Notes for 0.6.8 and earlier are on the [releases page](https://github.com/rikka-chunibyo/RayLiminal/releases).

## 0.6.10

### Fixes

- **Windows:** Enter, Backspace, and Tab reach apps once and in the order you typed. Before, most apps received them twice.
- Loading a damaged or missing workspace keeps your screens open and says what is wrong. Before, it closed them all.
- A crash or power cut while RayLiminal saves the layout can no longer damage it.
- **Android:** a layout change made just before you leave the app is saved.
- Pressing Enter in the name field saves a workspace.
- **Windows:** capture folders left behind by a crash are removed when RayLiminal starts, once they are a day old.
- GPU capture no longer stops because of an unrelated earlier graphics error.

## 0.6.9

### Fixes

- Folders left behind by a crash or an old setup are removed when RayLiminal starts, once they are a day old.
- Closing RayLiminal while it prepares an update no longer leaves the download behind.
- GPU capture works on more Linux distributions. It needed the C library of Ubuntu 26.04 before, and now that of Ubuntu 24.04.
- Setup installs everything that building the KDE pointer needs. Before, the build could fail with a message about ECM.
- **Enter VR** keeps options such as `--cpu-capture` when it restarts RayLiminal.
- Messages about missing components name the right page.

### Releases

- GitHub now tests, builds, and publishes RayLiminal.
