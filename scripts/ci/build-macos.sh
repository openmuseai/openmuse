#!/usr/bin/env bash
# Unique macOS build entry: codegen -> engine assets -> Rust core -> @muse
# packages -> closure -> pack -> verify -> SHA256SUMS.
#
# Same contract as scripts/ci/build-windows.ps1 so a developer Mac and a GitHub
# macos-14 runner produce the same tree under frontend/client/dist/macos/.
#
#   ./scripts/ci/build-macos.sh
#   ./scripts/ci/build-macos.sh --dry-run
#   ./scripts/ci/build-macos.sh --profile debug --skip-codegen --skip-engine-assets
set -euo pipefail

ROOT=""
PROFILE="release"
CARGO_PROFILE=""
RUST_TARGETS=""
SKIP_PREFLIGHT=0
SKIP_CODEGEN=0
SKIP_ENGINE_ASSETS=0
SKIP_CORE_BUILD=0
SKIP_PACKAGES=0
SKIP_CLOSURE=0
REBUILD_CLOSURE=0
SKIP_ZIP=0
SKIP_VERIFY=0
SKIP_TESTS=0
DRY_RUN=0

usage() {
  cat <<'EOF'
usage: build-macos.sh [options]

  --root <path>
  --profile release|debug
  --cargo-profile <name>     cargo-make profile (default: production-mac-<arch>)
  --rust-targets <list>      rustup targets (informational; first is native)
  --skip-preflight
  --skip-codegen
  --skip-engine-assets
  --skip-core-build
  --skip-packages
  --skip-closure
  --rebuild-closure
  --skip-zip
  --skip-verify
  --skip-tests
  --dry-run
  -h, --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) ROOT="$2"; shift 2 ;;
    --profile) PROFILE="$2"; shift 2 ;;
    --cargo-profile) CARGO_PROFILE="$2"; shift 2 ;;
    --rust-targets) RUST_TARGETS="$2"; shift 2 ;;
    --skip-preflight) SKIP_PREFLIGHT=1; shift ;;
    --skip-codegen) SKIP_CODEGEN=1; shift ;;
    --skip-engine-assets) SKIP_ENGINE_ASSETS=1; shift ;;
    --skip-core-build) SKIP_CORE_BUILD=1; shift ;;
    --skip-packages) SKIP_PACKAGES=1; shift ;;
    --skip-closure) SKIP_CLOSURE=1; shift ;;
    --rebuild-closure) REBUILD_CLOSURE=1; shift ;;
    --skip-zip) SKIP_ZIP=1; shift ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "$ROOT" ]]; then
  ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
fi
ROOT="$(cd "$ROOT" && pwd)"

export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8
export PATH="${HOME}/.pub-cache/bin:${PATH}"

CLIENT_DIR="${ROOT}/frontend/client"
FRONTEND_DIR="${CLIENT_DIR}/frontend"
FLUTTER_DIR="${FRONTEND_DIR}/appflowy_flutter"
SCRIPTS_DIR="${CLIENT_DIR}/scripts"
VENDORS_DIR="${ROOT}/vendors"
OUT_DIR="${CLIENT_DIR}/dist/macos"
MUSE_STEP="${SCRIPT_DIR}/run_muse_step.py"
ENGINE_ASSETS="${FLUTTER_DIR}/tool/build_macos_engine_assets.sh"

arch="$(uname -m)"
case "$arch" in
  arm64)
    NATIVE_TARGET="aarch64-apple-darwin"
    DEFAULT_CARGO_RELEASE="production-mac-arm64"
    DEFAULT_CARGO_DEBUG="development-mac-arm64"
    ;;
  x86_64)
    NATIVE_TARGET="x86_64-apple-darwin"
    DEFAULT_CARGO_RELEASE="production-mac-x86_64"
    DEFAULT_CARGO_DEBUG="development-mac-x86_64"
    ;;
  *)
    echo "unsupported macOS arch: $arch" >&2
    exit 1
    ;;
esac

if [[ -z "$RUST_TARGETS" ]]; then
  RUST_TARGETS="$NATIVE_TARGET"
fi
if [[ -z "$CARGO_PROFILE" ]]; then
  if [[ "$PROFILE" == "debug" ]]; then
    CARGO_PROFILE="$DEFAULT_CARGO_DEBUG"
  else
    CARGO_PROFILE="$DEFAULT_CARGO_RELEASE"
  fi
fi

STEPS=()
step() { printf '\033[0;36m==> %s\033[0m\n' "$1"; }

run_step() {
  local name="$1"
  shift
  step "$name"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '    [dry-run] %s\n' "$*"
    STEPS+=("${name}|0")
    return 0
  fi
  local start end elapsed
  start="$(date +%s)"
  "$@"
  end="$(date +%s)"
  elapsed=$((end - start))
  STEPS+=("${name}|${elapsed}")
  printf '    %s done in %ss\n' "$name" "$elapsed"
}

need_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "$1 was not found on PATH; run scripts/ci/bootstrap-macos.sh first" >&2
    exit 1
  fi
}

python_cmd() {
  if command -v python3 >/dev/null 2>&1; then
    printf '%s\n' python3
  elif command -v python >/dev/null 2>&1; then
    printf '%s\n' python
  else
    echo "python is required" >&2
    exit 1
  fi
}

git_head() {
  local dir="$1"
  git -C "$dir" rev-parse HEAD 2>/dev/null | head -1 || printf 'unknown\n'
}

generated_dart_sources() {
  find "${FLUTTER_DIR}/lib" \( -name '*.freezed.dart' -o -name '*.g.dart' \) -type f 2>/dev/null | wc -l | tr -d ' '
}

PYTHON="$(python_cmd)"

# --- 1. preflight ------------------------------------------------------------
preflight() {
  if [[ "$SKIP_PREFLIGHT" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  need_cmd node
  need_cmd pnpm
  need_cmd cargo
  need_cmd flutter
  local flutter_v
  flutter_v="$(flutter --version 2>/dev/null | head -1 || true)"
  printf '    flutter: %s\n' "$flutter_v"
  if [[ "$flutter_v" != *"3.27."* ]]; then
    echo "the desktop packs require Flutter 3.27.x; found: ${flutter_v:-unknown}" >&2
    exit 1
  fi
  if [[ ! -d "$VENDORS_DIR" ]]; then
    echo "vendors/ is missing; run scripts/ci/bootstrap-macos.sh" >&2
    exit 1
  fi
  pwsh "${SCRIPT_DIR}/fetch-vendors.ps1" -Root "$ROOT" -Verify -WithHarness
  local harness="${VENDORS_DIR}/deepseek-harness"
  if [[ ! -f "${harness}/package.json" ]]; then
    echo "vendors/deepseek-harness is missing; run fetch-vendors.ps1 -WithHarness" >&2
    exit 1
  fi
  if [[ ! -d "${harness}/node_modules" ]]; then
    echo "vendors/deepseek-harness has no dependencies; run pnpm install --dir vendors/deepseek-harness" >&2
    exit 1
  fi
  local parent_link
  parent_link="$(dirname "$ROOT")/vendors"
  if [[ ! -d "${parent_link}/ioffice" ]]; then
    ln -sfn "$VENDORS_DIR" "$parent_link"
    printf '    created parent vendors link %s\n' "$parent_link"
  fi
  "$PYTHON" "$MUSE_STEP" info --root "$ROOT"
}

# --- 2. generated Dart sources ----------------------------------------------
codegen() {
  if [[ "$SKIP_CODEGEN" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  (cd "$FLUTTER_DIR" && flutter pub get)
  local generate="${FRONTEND_DIR}/scripts/code_generation/generate.sh"
  if [[ ! -f "$generate" ]]; then
    echo "code generation script not found: $generate" >&2
    exit 1
  fi
  chmod +x "$generate" \
    "${FRONTEND_DIR}/scripts/code_generation/language_files/generate_language_files.sh" \
    "${FRONTEND_DIR}/scripts/code_generation/flowy_icons/generate_flowy_icons.sh" \
    "${FRONTEND_DIR}/scripts/code_generation/freezed/generate_freezed.sh"
  # generate.sh does not use set -e, so judge the step by what it produced
  # (same reason Windows stopped trusting generate.cmd's exit code).
  bash "$generate" || true
  local count
  count="$(generated_dart_sources)"
  if [[ "$count" -eq 0 ]]; then
    printf '    generate.sh produced no generated sources; running build_runner directly\n'
    local package
    for package in "$FLUTTER_DIR" "${FLUTTER_DIR}/packages"/*; do
      [[ -d "$package" ]] || continue
      [[ -f "${package}/pubspec.yaml" ]] || continue
      grep -q 'build_runner' "${package}/pubspec.yaml" || continue
      printf '      build_runner build in %s\n' "$(basename "$package")"
      (cd "$package" && flutter pub get && dart run build_runner build -d)
    done
    count="$(generated_dart_sources)"
    if [[ "$count" -eq 0 ]]; then
      echo "code generation produced no *.freezed.dart / *.g.dart; no generated Dart source is tracked, so the Flutter build cannot succeed" >&2
      exit 1
    fi
  fi
  printf '    generated sources: %s files under appflowy_flutter/lib\n' "$count"

  local brand="${SCRIPTS_DIR}/apply-brand.py"
  if [[ -f "$brand" ]]; then
    (cd "$SCRIPTS_DIR" && "$PYTHON" "$brand")
  fi
}

# --- 3. bundled engines ------------------------------------------------------
engine_assets() {
  if [[ "$SKIP_ENGINE_ASSETS" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -x "$ENGINE_ASSETS" && ! -f "$ENGINE_ASSETS" ]]; then
    echo "engine assets script not found: $ENGINE_ASSETS" >&2
    exit 1
  fi
  chmod +x "$ENGINE_ASSETS"
  bash "$ENGINE_ASSETS"
  local helix="${FLUTTER_DIR}/assets/engines/helix"
  local viewer="${FLUTTER_DIR}/assets/engines/open-file-viewer"
  if [[ -d "$helix" ]]; then
    local n size
    n="$(find "$helix" -type f | wc -l | tr -d ' ')"
    size="$(du -sm "$helix" | awk '{print $1}')"
    printf '    %-18s %s files, %s MB\n' helix "$n" "$size"
  fi
  if [[ -d "$viewer" ]]; then
    local n size
    n="$(find "$viewer" -type f | wc -l | tr -d ' ')"
    size="$(du -sm "$viewer" | awk '{print $1}')"
    printf '    %-18s %s files, %s MB\n' open-file-viewer "$n" "$size"
  fi
}

# --- 4. Rust core ------------------------------------------------------------
rust_core() {
  if [[ "$SKIP_CORE_BUILD" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  need_cmd rustup
  local target
  IFS=',' read -r -a targets <<< "$RUST_TARGETS"
  pushd "$FRONTEND_DIR" >/dev/null
  for target in "${targets[@]}"; do
    target="$(echo "$target" | xargs)"
    [[ -n "$target" ]] || continue
    rustup target add "$target"
  done
  popd >/dev/null
  "$PYTHON" "$MUSE_STEP" core --root "$ROOT" --cargo-profile "$CARGO_PROFILE"
}

# --- 5. @muse packages -------------------------------------------------------
muse_packages() {
  if [[ "$SKIP_PACKAGES" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  local args=("$MUSE_STEP" packages --root "$ROOT")
  if [[ "$SKIP_TESTS" -eq 1 ]]; then
    args+=(--skip-tests)
  fi
  "$PYTHON" "${args[@]}"
}

# --- 6. packaged Node runtime ------------------------------------------------
muse_closure() {
  if [[ "$SKIP_CLOSURE" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  # build-muse-closure.py --skip-pack tries shutil.rmtree() on package-lock.json,
  # which is a file, so the Windows-recorded integrity hashes survive. macOS
  # `npm pack` then produces different gzip metadata for the same @muse sources
  # and npm dies with EINTEGRITY (run 35483234069).
  local lock="${ROOT}/tmp/muse-closure/package-lock.json"
  if [[ -e "$lock" ]]; then
    rm -f "$lock"
    printf '    dropped package-lock.json so npm cannot reuse Windows integrity hashes\n'
  fi
  "$PYTHON" "${SCRIPT_DIR}/patch-muse-closure.py" --root "$ROOT" || true
  local args=("${SCRIPTS_DIR}/build-muse-closure.py")
  if [[ "$REBUILD_CLOSURE" -eq 0 ]]; then
    args+=(--skip-pack)
  fi
  (cd "$SCRIPTS_DIR" && "$PYTHON" "${args[@]}")
}

# --- 7. Flutter build + .app + zip ------------------------------------------
pack_macos() {
  local args=("${SCRIPTS_DIR}/pack-macos-client.py" --skip-core-build --skip-packages)
  if [[ "$PROFILE" == "debug" ]]; then
    args+=(--debug)
  fi
  if [[ "$SKIP_TESTS" -eq 1 ]]; then
    args+=(--skip-tests)
  fi
  if [[ "$SKIP_ZIP" -eq 1 ]]; then
    args+=(--skip-zip)
  fi
  "$PYTHON" "${args[@]}"
}

# --- 8. verification ---------------------------------------------------------
verify_app() {
  if [[ "$SKIP_VERIFY" -eq 1 ]]; then
    printf '    skipped\n'
    return 0
  fi
  local verify="${SCRIPTS_DIR}/verify-macos-app.py"
  if [[ ! -f "$verify" ]]; then
    printf '    verify-macos-app.py not found; skipping\n'
    return 0
  fi
  (cd "$SCRIPTS_DIR" && "$PYTHON" "$verify")
}

# --- 9. artifacts ------------------------------------------------------------
write_artifacts() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '    [dry-run] would write SHA256SUMS.txt and build-info.txt under %s\n' "$OUT_DIR"
    return 0
  fi
  if [[ ! -d "$OUT_DIR" ]]; then
    printf '    no output directory at %s\n' "$OUT_DIR"
    return 0
  fi
  local sums="${OUT_DIR}/SHA256SUMS.txt"
  : > "$sums"
  local file
  # Only hash regular files in the dist folder (zip, aliases, info), not the
  # unpacked .app tree — that tree is rebuilt from the zip on the download side.
  find "$OUT_DIR" -maxdepth 1 -type f ! -name 'SHA256SUMS.txt' ! -name 'build-info.txt' \
    | sort | while read -r file; do
      local hash name
      hash="$(shasum -a 256 "$file" | awk '{print $1}')"
      name="$(basename "$file")"
      printf '%s  %s\n' "$hash" "$name"
    done > "$sums"
  {
    printf 'profile:        %s\n' "$PROFILE"
    printf 'cargo profile:  %s\n' "$CARGO_PROFILE"
    printf 'rust targets:   %s\n' "$RUST_TARGETS"
    printf 'arch:           %s\n' "$arch"
    printf 'repository:     %s\n' "$(git_head "$ROOT")"
    printf 'client:         %s\n' "$(git_head "$CLIENT_DIR")"
    printf 'built at:       %s UTC\n' "$(date -u '+%Y-%m-%d %H:%M:%S')"
  } > "${OUT_DIR}/build-info.txt"
  printf '\n'
  local item
  for item in "$OUT_DIR"/*; do
    if [[ -d "$item" ]]; then
      printf '  %-42s dir\n' "$(basename "$item")"
    else
      local mb
      mb="$(du -m "$item" | awk '{print $1}')"
      printf '  %-42s %s MB\n' "$(basename "$item")" "$mb"
    fi
  done
}

run_step 'preflight' preflight
run_step 'code generation and brand files' codegen
run_step 'engine assets (Helix + open-file-viewer)' engine_assets
run_step 'rust core (cargo make)' rust_core
run_step '@muse packages' muse_packages
run_step 'muse closure' muse_closure
run_step 'pack macos client' pack_macos
run_step 'verify macos app' verify_app
run_step 'artifacts' write_artifacts

printf '\nbuild summary\n'
for row in "${STEPS[@]}"; do
  IFS='|' read -r name seconds <<< "$row"
  printf '  %-36s %7ss\n' "$name" "$seconds"
done
if [[ "$DRY_RUN" -eq 1 ]]; then
  printf '\ndry run: nothing was executed\n'
  exit 0
fi
printf '\nartifacts: %s\n' "$OUT_DIR"
