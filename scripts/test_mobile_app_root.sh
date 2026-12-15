#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
python3 "$repo_root/scripts/ci/prepare-smart-document.py" --fetch
command -v rg >/dev/null || { echo "ripgrep is required for the Mobile source boundary check" >&2; exit 1; }
gradle_home="${OPENMUSE_GRADLE_HOME:-$repo_root/target/mobile-gradle-cache}"
export GRADLE_USER_HOME="$gradle_home"
# The default composition obtains its document/dataset/realtime libraries from
# Dart native-asset hooks. Only Paired needs an explicit JNI/XCFramework build.
# Legacy Office engines retain their separate, explicitly selected test targets.
"$repo_root/scripts/build_paired_relay_mobile_artifacts.sh"
python3 -m unittest discover -s scripts/ci -p test_verify_mobile_package.py

(
  cd plugins/pdf-component
  export KSP_MAC_EDIT_DYLIB="$repo_root/../pdf-product/sdk/assets/native/libkspfreetext.dylib"
  export KSP_PDFIUM_VIEWER_DYLIB="$repo_root/../pdf-product/sdk/assets/native/libpdfium.dylib"
  flutter pub get --enforce-lockfile
  flutter analyze --no-pub
  flutter test --no-pub
)
(cd packages/openmuse_host_shell && flutter analyze && flutter test)
(cd app/openmuse_mobile && flutter analyze)
"$repo_root/scripts/test_mobile_app.sh"
apk="app/openmuse_mobile/build/app/outputs/flutter-apk/app-debug.apk"
(cd app/openmuse_mobile && flutter build apk --debug --target-platform android-arm64)
python3 scripts/ci/verify-mobile-package.py --apk "$apk" \
  > app/openmuse_mobile/build/mobile-native-verification.json
cat app/openmuse_mobile/build/mobile-native-verification.json
(cd app/openmuse_mobile && flutter build ios --debug --no-codesign)
(cd app/openmuse_host && flutter analyze && flutter test)

if rg -n "openmuse_dsh_plugin|openmuse_helix_plugin|flutter_pty|NativeProcess" \
  app/openmuse_mobile/lib app/openmuse_mobile/pubspec.yaml packages/openmuse_host_shell; then
  echo "Mobile composition imports a concrete Desktop Plugin/runtime" >&2
  exit 1
fi
