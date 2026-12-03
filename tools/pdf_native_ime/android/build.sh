#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
sdk="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
build_tools="$sdk/build-tools/37.0.0"
android="$sdk/platforms/android-35/android.jar"
out="$root/target/pdf-native-ime/android/ui-probe"
mkdir -p "$out/classes" "$out/dex"
javac -source 8 -target 8 -classpath "$android" -d "$out/classes" "$root/tools/pdf_native_ime/android/ImeInstrumentation.java"
"$build_tools/d8" --lib "$android" --min-api 23 --output "$out/dex" "$out/classes/com/openmuseai/qa/pdfime/ImeInstrumentation.class"
"$build_tools/aapt" package -f -M "$root/tools/pdf_native_ime/android/AndroidManifest.xml" -I "$android" -F "$out/unsigned.apk"
(cd "$out/dex" && "$build_tools/aapt" add "$out/unsigned.apk" classes.dex)
"$build_tools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"
"$build_tools/apksigner" sign --ks "$HOME/.android/debug.keystore" --ks-key-alias androiddebugkey --ks-pass pass:android --key-pass pass:android --out "$out/probe.apk" "$out/aligned.apk"
echo "$out/probe.apk"
