#!/usr/bin/env bash
# Print the macOS toolchain the Flutter / cargo-make build will actually see.
#
# Pair of .github/workflows/diagnose-macos.yml. Takes minutes, not hours, so it
# is the first thing to run when a full macos-build.yml job cannot start Xcode,
# Flutter, or cargo-make.
#
#   ./scripts/ci/diagnose-macos.sh
#   ./scripts/ci/diagnose-macos.sh --check-build
set -euo pipefail

CHECK_BUILD=0
ROOT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check-build) CHECK_BUILD=1; shift ;;
    --root) ROOT="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "$ROOT" ]]; then
  ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
fi

section() { printf '\n\033[0;36m==> %s\033[0m\n' "$1"; }
kv() { printf '  %-18s %s\n' "$1" "$2"; }

section "host"
kv sw_vers "$(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
kv arch "$(uname -m)"
kv uname "$(uname -a)"
kv cwd "$(pwd)"
kv root "$ROOT"

section "xcode"
if xcode-select -p >/dev/null 2>&1; then
  kv xcode-select "$(xcode-select -p)"
else
  kv xcode-select "MISSING"
fi
if command -v xcodebuild >/dev/null 2>&1; then
  xcodebuild -version 2>/dev/null | sed 's/^/  /'
else
  kv xcodebuild "MISSING"
fi
if command -v pod >/dev/null 2>&1; then
  kv cocoapods "$(pod --version 2>/dev/null | head -1)"
else
  kv cocoapods "MISSING"
fi

section "python / node / rust"
command -v python3 >/dev/null && kv python3 "$(python3 --version 2>&1)" || kv python3 MISSING
command -v node >/dev/null && kv node "$(node --version)" || kv node MISSING
command -v pnpm >/dev/null && kv pnpm "$(pnpm --version)" || kv pnpm MISSING
command -v rustc >/dev/null && kv rustc "$(rustc --version)" || kv rustc MISSING
command -v cargo >/dev/null && kv cargo "$(cargo --version)" || kv cargo MISSING
command -v rustup >/dev/null && kv rustup "$(rustup --version 2>/dev/null | head -1)" || kv rustup MISSING
if command -v rustup >/dev/null 2>&1; then
  printf '  rustup show:\n'
  rustup show 2>/dev/null | sed 's/^/    /' || true
fi
if cargo make --version >/dev/null 2>&1; then
  kv cargo-make "$(cargo make --version 2>/dev/null | head -1)"
elif command -v cargo-make >/dev/null 2>&1; then
  kv cargo-make "$(cargo-make --version 2>/dev/null | head -1)"
else
  kv cargo-make "MISSING (cargo make --version failed)"
fi
command -v protoc >/dev/null && kv protoc "$(protoc --version 2>/dev/null | head -1)" || kv protoc MISSING
command -v protoc-gen-dart >/dev/null && kv protoc-gen-dart present || kv protoc-gen-dart MISSING
command -v pwsh >/dev/null && kv pwsh "$(pwsh -NoLogo -Command 'Write-Output $PSVersionTable.PSVersion.ToString()' 2>/dev/null | tail -1)" || kv pwsh MISSING

section "flutter"
if command -v flutter >/dev/null 2>&1; then
  flutter --version | sed 's/^/  /'
  printf '\n  flutter doctor -v:\n'
  flutter doctor -v | sed 's/^/  /' || true
else
  kv flutter MISSING
fi

if [[ "$CHECK_BUILD" -eq 1 ]]; then
  section "scratch flutter build macos"
  if ! command -v flutter >/dev/null 2>&1; then
    echo "flutter is missing; cannot run --check-build" >&2
    exit 1
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/muse-macos-diag.XXXXXX")"
  flutter config --enable-macos-desktop >/dev/null
  (
    cd "$scratch"
    flutter create --platforms=macos diag_app
    cd diag_app
    flutter build macos --debug
  )
  printf '  scratch build succeeded in %s\n' "$scratch"
  rm -rf "$scratch"
fi

printf '\ndiagnose-macos: done\n'
