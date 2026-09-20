#!/usr/bin/env bash
# Prepare a macOS machine (or a GitHub macos-14 runner) for the OpenMuse build.
#
# The workflow stays thin: it checks the repository out, installs Rust / Flutter
# / Node with the official actions, and then calls this script and
# build-macos.sh. Everything project specific lives here so the same command
# works on a developer Mac and on CI.
#
#   ./scripts/ci/bootstrap-macos.sh
#   ./scripts/ci/bootstrap-macos.sh --skip-vendors --skip-cargo-make
set -euo pipefail

ROOT=""
RUST_TARGETS=""
CARGO_MAKE_VERSION="0.37.18"
PNPM_VERSION="11.7.0"
NODE_MAJOR="24"
HELIX_RUST="1.90.0"
SKIP_VENDORS=0
SKIP_HARNESS=0
SKIP_CARGO_MAKE=0
SKIP_FLUTTER_CHECK=0
SKIP_PROTOBUF=0

usage() {
  cat <<'EOF'
usage: bootstrap-macos.sh [options]

  --root <path>             repository root (default: parent of scripts/ci)
  --rust-targets <list>     comma-separated rustup targets
  --cargo-make-version <v>  cargo-make pin (default: 0.37.18)
  --skip-vendors            do not fetch vendors/ or install the harness
  --skip-harness            fetch vendors/ but skip pnpm install in the harness
  --skip-cargo-make         do not install cargo-make
  --skip-flutter-check      do not require Flutter 3.27.x
  --skip-protobuf           do not install protoc / protoc-gen-dart
  -h, --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) ROOT="$2"; shift 2 ;;
    --rust-targets) RUST_TARGETS="$2"; shift 2 ;;
    --cargo-make-version) CARGO_MAKE_VERSION="$2"; shift 2 ;;
    --skip-vendors) SKIP_VENDORS=1; shift ;;
    --skip-harness) SKIP_HARNESS=1; shift ;;
    --skip-cargo-make) SKIP_CARGO_MAKE=1; shift ;;
    --skip-flutter-check) SKIP_FLUTTER_CHECK=1; shift ;;
    --skip-protobuf) SKIP_PROTOBUF=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "$ROOT" ]]; then
  ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
fi
ROOT="$(cd "$ROOT" && pwd)"

PROBLEMS=()
REPORT=()

step() { printf '\033[0;36m==> %s\033[0m\n' "$1"; }
note() { printf '    %s\n' "$1"; }
ok() { REPORT+=("ok|$1|$2"); printf '  %-16s %s\n' "$1" "$2"; }
fail() { PROBLEMS+=("$1"); printf '  ! %s\n' "$1" >&2; }

version_of() {
  # Print the first non-empty line of `cmd args` when the command exists and
  # exits 0. Optional last argument /regex/ must match that line, so
  # `cargo make --version` printing "error: no such command: make" is not a
  # version (Windows finding #2).
  local cmd="$1"
  shift
  local pattern=""
  local args=()
  if [[ $# -gt 0 ]]; then
    local last
    eval "last=\${$#}"
    case "$last" in
      /*/)
        pattern="${last#/}"
        pattern="${pattern%/}"
        if [[ $# -gt 1 ]]; then
          args=("${@:1:$(($#-1))}")
        fi
        ;;
      *)
        args=("$@")
        ;;
    esac
  fi
  command -v "$cmd" >/dev/null 2>&1 || return 1
  local out
  if ! out="$("$cmd" "${args[@]}" 2>&1)"; then
    return 1
  fi
  local first
  first="$(printf '%s\n' "$out" | awk 'NF {print; exit}')"
  [[ -n "$first" ]] || return 1
  if [[ -n "$pattern" ]] && ! [[ "$first" =~ $pattern ]]; then
    return 1
  fi
  printf '%s\n' "$first"
}

ensure_parent_vendors_link() {
  local parent target link
  parent="$(dirname "$ROOT")"
  target="${ROOT}/vendors"
  link="${parent}/vendors"
  [[ -d "$target" ]] || return 0
  if [[ -e "$link" || -L "$link" ]]; then
    note "$link already exists"
    return 0
  fi
  ln -sfn "$target" "$link"
  note "created symlink $link -> $target"
}

arch="$(uname -m)"
case "$arch" in
  arm64) DEFAULT_TARGET="aarch64-apple-darwin" ;;
  x86_64) DEFAULT_TARGET="x86_64-apple-darwin" ;;
  *) DEFAULT_TARGET="" ;;
esac
if [[ -z "$RUST_TARGETS" ]]; then
  RUST_TARGETS="$DEFAULT_TARGET"
fi

step "environment ($(sw_vers -productName) $(sw_vers -productVersion), $arch)"
ok os "$(sw_vers -productName) $(sw_vers -productVersion) ($arch)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  fail "a macOS host is required"
fi

# --- Xcode -------------------------------------------------------------------
if xcode-select -p >/dev/null 2>&1; then
  ok xcode-select "$(xcode-select -p)"
else
  fail "xcode-select has no developer directory; install Xcode"
fi
if command -v xcodebuild >/dev/null 2>&1; then
  ok xcodebuild "$(xcodebuild -version 2>/dev/null | head -1)"
else
  fail "xcodebuild is missing; the Flutter macOS build needs the full Xcode app"
fi

# --- python / git / tar / pwsh ----------------------------------------------
if py="$(version_of python3 --version)"; then
  ok python "$py"
else
  fail "python3 is required (3.10+)"
fi
if g="$(version_of git --version)"; then
  ok git "$g"
else
  fail "git is required"
fi
if command -v tar >/dev/null 2>&1; then
  ok tar present
else
  fail "tar is required"
fi
if command -v pwsh >/dev/null 2>&1; then
  ok pwsh "$(pwsh -NoLogo -Command 'Write-Output $PSVersionTable.PSVersion.ToString()' 2>/dev/null | tail -1)"
elif [[ "$SKIP_VENDORS" -eq 1 ]]; then
  note "pwsh is missing; skipped because --skip-vendors"
else
  fail "pwsh is required to run scripts/ci/fetch-vendors.ps1 (GitHub macos runners ship it)"
fi

# --- cargo / rustup ----------------------------------------------------------
if cargo_v="$(version_of cargo --version)"; then
  ok cargo "$cargo_v"
else
  fail "cargo is missing; install Rust (rustup) or add the toolchain action"
fi

FRONTEND_DIR="${ROOT}/frontend/client/frontend"
if [[ ! -d "$FRONTEND_DIR" ]]; then
  FRONTEND_DIR="$ROOT"
fi

if command -v rustup >/dev/null 2>&1 && command -v cargo >/dev/null 2>&1; then
  step "rust targets: ${RUST_TARGETS}"
  IFS=',' read -r -a targets <<< "$RUST_TARGETS"
  pushd "$FRONTEND_DIR" >/dev/null
  for target in "${targets[@]}"; do
    target="$(echo "$target" | xargs)"
    [[ -n "$target" ]] || continue
    if rustup target add "$target"; then
      ok "rust target" "$target"
    else
      fail "rustup target add $target failed"
    fi
  done
  popd >/dev/null
  step "helix toolchain ${HELIX_RUST} (engine assets pin cargo +${HELIX_RUST})"
  if rustup toolchain install "$HELIX_RUST" --profile minimal; then
    ok "helix rust" "$HELIX_RUST"
  else
    fail "rustup toolchain install ${HELIX_RUST} failed (hx is built with cargo +${HELIX_RUST})"
  fi
fi

# --- cargo-make --------------------------------------------------------------
if [[ "$SKIP_CARGO_MAKE" -eq 0 ]]; then
  cargo_make=""
  cargo_make="$(version_of cargo-make --version "/^cargo-make[[:space:]]+[0-9]/")" || true
  if [[ -z "$cargo_make" ]]; then
    cargo_make="$(version_of cargo make --version "/^cargo-make[[:space:]]+[0-9]/")" || true
  fi
  if [[ -n "$cargo_make" ]]; then
    if [[ "$cargo_make" == *"$CARGO_MAKE_VERSION"* ]]; then
      ok cargo-make "$cargo_make"
    else
      ok cargo-make "$cargo_make (pin: ${CARGO_MAKE_VERSION})"
      note "note: $cargo_make is installed; the build is verified with ${CARGO_MAKE_VERSION}"
    fi
  elif command -v cargo >/dev/null 2>&1; then
    step "installing cargo-make ${CARGO_MAKE_VERSION}"
    installed=""
    for attempt in locked unlocked caret; do
      case "$attempt" in
        locked) extra=(install cargo-make --version "$CARGO_MAKE_VERSION" --locked) ;;
        unlocked)
          note "note: --locked failed; retrying without it"
          extra=(install cargo-make --version "$CARGO_MAKE_VERSION")
          ;;
        caret)
          note "note: ${CARGO_MAKE_VERSION} failed to build; retrying with the newest 0.37.x"
          extra=(install cargo-make --version '^0.37')
          ;;
      esac
      cargo "${extra[@]}" || true
      installed="$(version_of cargo-make --version "/^cargo-make[[:space:]]+[0-9]/")" || true
      if [[ -z "$installed" ]]; then
        installed="$(version_of cargo make --version "/^cargo-make[[:space:]]+[0-9]/")" || true
      fi
      [[ -n "$installed" ]] && break
    done
    if [[ -n "$installed" ]]; then
      ok cargo-make "$installed (installed)"
    else
      fail "could not install a usable cargo-make (tried ${CARGO_MAKE_VERSION} and ^0.37)"
    fi
  fi
fi

# --- node / pnpm -------------------------------------------------------------
if node_v="$(version_of node --version)"; then
  if [[ "$node_v" != "v${NODE_MAJOR}."* ]]; then
    note "note: node $node_v is installed; the build is verified with node v${NODE_MAJOR}"
  fi
  ok node "$node_v"
else
  fail "node is required (v${NODE_MAJOR})"
fi
pnpm_v="$(version_of pnpm --version || true)"
if [[ -z "$pnpm_v" ]] && command -v npm >/dev/null 2>&1; then
  step "installing pnpm ${PNPM_VERSION}"
  npm install --global "pnpm@${PNPM_VERSION}" || true
  pnpm_v="$(version_of pnpm --version || true)"
fi
if [[ -n "$pnpm_v" ]]; then
  if [[ "$pnpm_v" == *"$PNPM_VERSION"* ]]; then
    ok pnpm "$pnpm_v"
  else
    ok pnpm "$pnpm_v (pin: ${PNPM_VERSION})"
  fi
else
  fail "pnpm is required (npm install --global pnpm@${PNPM_VERSION})"
fi

# --- flutter -----------------------------------------------------------------
if [[ "$SKIP_FLUTTER_CHECK" -eq 0 ]]; then
  flutter_v="$(version_of flutter --version || true)"
  if [[ -n "$flutter_v" ]]; then
    if [[ "$flutter_v" == *"3.27."* ]]; then
      ok flutter "$flutter_v"
    else
      fail "the desktop packs require Flutter 3.27.x; found $flutter_v"
    fi
  else
    fail "flutter is missing; install Flutter 3.27.4 or let the workflow action do it"
  fi
  flutter_bin="$(command -v flutter || true)"
  if [[ -n "$flutter_bin" ]]; then
    export FLUTTER_HOME="$(cd "$(dirname "$flutter_bin")/.." && pwd)"
    note "FLUTTER_HOME=${FLUTTER_HOME}"
  fi
  if command -v flutter >/dev/null 2>&1; then
    flutter config --enable-macos-desktop >/dev/null
  fi
fi

# --- protobuf / protoc-gen-dart ---------------------------------------------
if [[ "$SKIP_PROTOBUF" -eq 0 ]]; then
  if ! command -v protoc >/dev/null 2>&1; then
    if command -v brew >/dev/null 2>&1; then
      step "installing protobuf (protoc)"
      brew install protobuf || fail "brew install protobuf failed"
    else
      fail "protoc is missing and Homebrew is not available"
    fi
  fi
  if command -v protoc >/dev/null 2>&1; then
    ok protoc "$(protoc --version 2>/dev/null | head -1)"
  fi
  export PATH="${HOME}/.pub-cache/bin:${PATH}"
  if ! command -v protoc-gen-dart >/dev/null 2>&1; then
    if command -v dart >/dev/null 2>&1; then
      step "activating protoc_plugin 21.1.2"
      dart pub global activate protoc_plugin 21.1.2
    else
      fail "dart is missing; cannot activate protoc-gen-dart"
    fi
  fi
  if command -v protoc-gen-dart >/dev/null 2>&1; then
    ok protoc-gen-dart present
  else
    fail "protoc-gen-dart is not on PATH (expected in \$HOME/.pub-cache/bin)"
  fi
fi

# --- vendors -----------------------------------------------------------------
if [[ "$SKIP_VENDORS" -eq 0 ]]; then
  step "vendors"
  pwsh "${SCRIPT_DIR}/fetch-vendors.ps1" -Root "$ROOT" -WithHarness
  ensure_parent_vendors_link
else
  note "vendors fetch skipped"
  ensure_parent_vendors_link
fi

# --- dsh harness -------------------------------------------------------------
if [[ "$SKIP_VENDORS" -eq 0 && "$SKIP_HARNESS" -eq 0 ]]; then
  step "dsh harness"
  harness="${ROOT}/vendors/deepseek-harness"
  if [[ ! -f "${harness}/package.json" ]]; then
    fail "vendors/deepseek-harness is missing; fetch-vendors.ps1 -WithHarness should have cloned it"
  elif [[ -d "${harness}/node_modules" ]]; then
    ok "dsh harness" "dependencies already installed"
  else
    note "pnpm install in ${harness} (this takes a few minutes)"
    if ! pnpm install --dir "$harness" --frozen-lockfile; then
      note "frozen lockfile install failed; retrying without it"
      pnpm install --dir "$harness"
    fi
    if [[ -d "${harness}/node_modules" ]]; then
      ok "dsh harness" "dependencies installed"
    else
      fail "pnpm install in ${harness} failed"
    fi
  fi
else
  note "dsh harness install skipped"
fi

# --- client packer lockfile cleanup ------------------------------------------
# Applied on the runner checkout (the client submodule is pinned). Harmless if
# the tree is already patched.
step "patch muse closure lockfile cleanup"
if python3 "${SCRIPT_DIR}/patch-muse-closure.py" --root "$ROOT"; then
  ok "closure patch" "build-muse-closure.py skip-pack removes package-lock.json"
else
  note "closure patch skipped; build-macos.sh still deletes the lockfile"
fi

printf '\n'
step "summary"
for row in "${REPORT[@]}"; do
  IFS='|' read -r mark name value <<< "$row"
  printf '  [%s] %-16s %s\n' "$mark" "$name" "$value"
done
if [[ ${#PROBLEMS[@]} -gt 0 ]]; then
  printf '\nbootstrap failed:\n' >&2
  for problem in "${PROBLEMS[@]}"; do
    printf '  - %s\n' "$problem" >&2
  done
  exit 1
fi
printf '\nbootstrap complete; next: ./scripts/ci/build-macos.sh\n'
