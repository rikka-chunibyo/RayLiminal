# Changelog

Each release takes its notes from here. Notes for 0.6.8 and earlier are on the [releases page](https://github.com/rikka-chunibyo/RayLiminal/releases).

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
