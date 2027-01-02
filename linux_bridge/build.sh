#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
out="$(realpath -m -- "${1:-$project_dir/dist/RayLiminal-linux-x86_64.tar.gz}")"
mkdir -p -- "$(dirname -- "$out")"
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT

"${GODOT_BIN:-godot}" --headless --path "$project_dir" --export-release "Linux x86_64" "$staging/RayLiminal.x86_64"
cp -- "$project_dir/assets/OFL-RayLiminalSansSC.txt" "$staging/"
gpu_build="${GPU_EXTENSION_BUILD:-}"
if [[ -z "$gpu_build" ]]; then
    : "${GODOT_CPP_DIR:?Set GODOT_CPP_DIR to godot-cpp 4.5, or GPU_EXTENSION_BUILD to a matching built extension}"
    gpu_build="$staging/gpu-build"
    cmake -S "$project_dir/linux_bridge/godot_gpu" -B "$gpu_build" \
        -DGODOT_CPP_DIR="$(realpath -- "$GODOT_CPP_DIR")" -DGODOTCPP_TARGET=template_release -DCMAKE_BUILD_TYPE=Release
    cmake --build "$gpu_build" --parallel 2
fi
cp -- "$gpu_build/rayliminal_gpu.so" "$gpu_build/rayliminal_gpu.gdextension" "$staging/"
# Build intermediates never belong in the archive.
if [[ "$gpu_build" == "$staging/gpu-build" ]]; then
    rm -rf -- "$gpu_build"
fi
if [[ -n "${KWIN_EFFECT_BUILD:-}" ]]; then
    pointer="$KWIN_EFFECT_BUILD/rayliminal-pointer.so"
    # A container may not be allowed to start KWin, so the version can also be given.
    version="${KWIN_VERSION:-$(kwin_wayland --version 2>/dev/null | awk '/^kwin / { print $2 }')}"
    if [[ -z "$version" ]] || ! bash "$project_dir/linux_bridge/setup-linux.sh" --check-kwin-pointer "$pointer" "$version"; then
        echo 'The bundled pointer must match the KWin version.' >&2
        exit 1
    fi
    cp -- "$pointer" "$staging/"
fi
# Unpacking applies the mode of this folder to the one it goes in, and mktemp makes it private.
chmod 755 -- "$staging"
tar -czf "$out" --owner=0 --group=0 -C "$staging" .
