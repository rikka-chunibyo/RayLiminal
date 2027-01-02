#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:-$project_dir/dist/windows}"
mkdir -p -- "$out"
out="$(realpath -- "$out")"
"${MINGW_CXX:-x86_64-w64-mingw32-g++}" -std=c++17 -O2 -Wall -Wextra -Werror \
    -mwindows -static -s "$project_dir/windows_bridge/rayneo_hid.cpp" \
    -lsetupapi -lhid -lws2_32 -o "$out/rayliminal-tracking.exe"
"${MINGW_CXX:-x86_64-w64-mingw32-g++}" -std=c++20 -O2 -Wall -Wextra -Werror \
    -municode -static -s "$project_dir/windows_bridge/desktop_capture.cpp" \
    -lgdi32 -luser32 -lcfgmgr32 -lsetupapi -lwinmm -o "$out/rayliminal-desktop.exe"
cp -- "$project_dir/windows_bridge/install-vdd.ps1" "$out/install-vdd.ps1"
"${GODOT_BIN:-godot}" --headless --path "$project_dir" --export-release "Windows x86_64" "$out/RayLiminal.exe"
