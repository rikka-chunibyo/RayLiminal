#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
: "${ANDROID_SDK_ROOT:?Set ANDROID_SDK_ROOT to your Android SDK directory}"
: "${JAVA_HOME:?Set JAVA_HOME to your JDK 17 directory}"
godot="${GODOT_BIN:-godot}"
out="${1:-$project_dir/dist/RayLiminal.apk}"
out="$(realpath -m -- "$out")"
mkdir -p -- "$(dirname -- "$out")"
template_dir="$project_dir/android/build"
if [[ ! -f "$template_dir/build.gradle" ]]; then
    template="${GODOT_ANDROID_TEMPLATE:-${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/4.5.1.stable/android_source.zip}"
    if [[ -f "$template" ]]; then
        mkdir -p -- "$template_dir"
        unzip -oq "$template" -d "$template_dir"
        printf '4.5.1.stable\n' > "$project_dir/android/.build_version"
    else
        "$godot" --headless --path "$project_dir" --install-android-build-template --editor --quit
    fi
fi
test -f "$template_dir/build.gradle" || { echo 'Install the Godot 4.5.1 Android build template first.' >&2; exit 1; }
touch "$project_dir/android/.gdignore"
package_dir="$template_dir/src/io/github/rikkachunibyo/rayliminal"
mkdir -p -- "$package_dir" "$template_dir/aidl"
cp -- "$project_dir"/android_bridge/src/*.java "$package_dir/"
cp -r -- "$project_dir/android_bridge/aidl/." "$template_dir/aidl/"
python3 - "$template_dir" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
manifest = root / 'AndroidManifest.xml'
text = manifest.read_text()
if 'android.hardware.usb.host' not in text:
    text = text.replace('<application', '<uses-feature android:name="android.hardware.usb.host" android:required="false" />\n    <application', 1)
if 'android.intent.category.LAUNCHER' not in text.split('<application', 1)[0]:
    query = '''<intent>
            <action android:name="android.intent.action.MAIN" />
            <category android:name="android.intent.category.LAUNCHER" />
        </intent>'''
    if '<queries>' in text:
        text = text.replace('<queries>', '<queries>' + query, 1)
    else:
        text = text.replace('<application', '<queries>' + query + '</queries>\n    <application', 1)
if 'io.github.rikkachunibyo.rayliminal.OutputSessionService' not in text:
    text = text.replace('<application', '''<uses-permission android:name="android.permission.WAKE_LOCK" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
    <application''', 1)
    text = text.replace('</application>', '''    <service
            android:name="io.github.rikkachunibyo.rayliminal.OutputSessionService"
            android:exported="false"
            android:stopWithTask="true"
            android:foregroundServiceType="specialUse">
            <property
                android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="Maintains a user-started wired external display workspace while the phone screen is off." />
        </service>
    </application>''', 1)
if 'rikka.shizuku.ShizukuProvider' not in text:
    text = text.replace('</application>', '''    <provider
            android:name="rikka.shizuku.ShizukuProvider"
            android:authorities="${applicationId}.shizuku"
            android:exported="true"
            android:multiprocess="false"
            android:permission="android.permission.INTERACT_ACROSS_USERS_FULL" />
    </application>''')
manifest.write_text(text)
gradle = root / 'build.gradle'
text = gradle.read_text()
if 'dev.rikka.shizuku:provider' not in text:
    text = text.replace('dependencies {', '''dependencies {
    implementation 'dev.rikka.shizuku:api:13.1.5'
    implementation 'dev.rikka.shizuku:provider:13.1.5'
''', 1)
    text = text.replace('android {', 'android {\n    buildFeatures { aidl = true }', 1)
    gradle.write_text(text)
PY
"$godot" --headless --path "$project_dir" --export-debug Android "$out"
"${ANDROID_BUILD_TOOLS:-$ANDROID_SDK_ROOT/build-tools/35.0.0}/apksigner" verify "$out"
