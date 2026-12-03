#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
core="${OPENMUSE_PDF_CORE_ROOT:-$repo_root/../ioffice/koffice/pdf/rebuild/pdf-rebuild}"
mode="${1:-simulator}"
case "$mode" in
  simulator) sdk=iphonesimulator; triple=arm64-apple-ios13.0-simulator ;;
  device) sdk=iphoneos; triple=arm64-apple-ios13.0 ;;
  *) echo 'Expected simulator or device' >&2; exit 2 ;;
esac
out="$repo_root/target/pdf-product-mobile/ios-$mode"
mkdir -p "$out"
# Explicit pinned dependency mode, matching the documented prebuilt contract.
# This does not claim the full PDFium source rebuild passed.
if [[ "$mode" == simulator ]]; then
  tar -xzf "$core/3rdparty/prebuilt/pdfium-ios-simulator-arm64-ksp.tgz" -C "$out" libpdfium.dylib
  expected=b9348c51fa81fc268fac9a45288af9092d0d2036d30f3f30140c65a374ce488f
else
  input="${OPENMUSE_IOS_DEVICE_PDFIUM:?Build ios-device-arm64 from pinned PDFium source first}"
  expected="${OPENMUSE_IOS_DEVICE_PDFIUM_SHA256:?Provide the verified device PDFium SHA-256}"
  cp "$input" "$out/libpdfium.dylib"
fi
printf '%s  %s\n' "$expected" "$out/libpdfium.dylib" | shasum -a 256 -c -
sources=(runtime/Error.cpp runtime/HandleRegistry.cpp runtime/PdfRuntime.cpp runtime/PdfiumLifecycle.cpp runtime/EditRuntime.cpp runtime/FontRuntime.cpp runtime/UnicodeText.cpp runtime/ObjectRuntime.cpp runtime/SaveRuntime.cpp runtime/OptimizeRuntime.cpp bridge/MacEditBridge.cpp product/ProductSession.cpp product/PageOperations.cpp product/ProductBridge.cpp product/ProductEditBridge.cpp)
source_args=()
for file in "${sources[@]}"; do source_args+=("$core/src/ksp/$file"); done
xcrun clang++ -target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
  -std=c++17 -femulated-tls -O2 -fPIC -dynamiclib -install_name @rpath/libksp_product.dylib \
  -I"$core/3rdparty/prebuilt/include" "${source_args[@]}" -L"$out" -lpdfium -o "$out/libksp_product.dylib"
install_name_tool -change ./libpdfium.dylib @loader_path/libpdfium.dylib "$out/libksp_product.dylib"
nm -gU "$out/libpdfium.dylib" | rg '_KSPTextObj_SetGlyphPositions$' > /dev/null
nm -gU "$out/libksp_product.dylib" | rg '_ksp_product_edit_abi_version$' > /dev/null
shasum -a 256 "$out/"*.dylib
