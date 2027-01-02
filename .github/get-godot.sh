#!/usr/bin/env bash
# Downloads Godot into DIRECTORY/godot. With "templates", also what the Linux and Windows exports need.
set -euo pipefail

version=4.5.1
source="https://github.com/godotengine/godot-builds/releases/download/$version-stable"
directory="${1:?Expected a directory}"
mkdir -p -- "$directory"

fetch() {
    curl -fsSL --retry 3 -o "$directory/$1" "$source/$1"
    echo "$2  $directory/$1" | sha512sum --check --quiet
}

fetch "Godot_v$version-stable_linux.x86_64.zip" \
    5bccbed65a94b82c7c319fdb15719ee8113a6e503976cc54e16f1c61fe95f3d74e5e40b8449b5bb89ff7f424574c20af01a4f5ef08b389e4dc338b245185b0b9
unzip -q -o "$directory/Godot_v$version-stable_linux.x86_64.zip" -d "$directory"
mv -- "$directory/Godot_v$version-stable_linux.x86_64" "$directory/godot"
if [[ "${2:-}" == templates ]]; then
    fetch "Godot_v$version-stable_export_templates.tpz" \
        8a65c73541184fbcf1a7afedb37c9c15ed0f3babdaafe36ff47ccc515548ac84bc7563ba5b94c253e6085b121ac608b7e03d35dfc0b2c8c690a646a8755b57e5
    templates="${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/$version.stable"
    mkdir -p -- "$templates"
    unzip -q -o -j "$directory/Godot_v$version-stable_export_templates.tpz" \
        templates/linux_release.x86_64 templates/windows_release_x86_64.exe -d "$templates"
fi
