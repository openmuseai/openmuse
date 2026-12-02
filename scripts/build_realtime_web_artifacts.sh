#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
crate="${OPENMUSE_REALTIME_CRATE:-$repo_root/../Muse-Plugin-Ecosystem/plugins/markdown/smart_document/runtime/appflowy_realtime}"
# Match the wasm-bindgen crate pinned by the existing runtime Cargo.toml.
test "$(wasm-bindgen --version)" = 'wasm-bindgen 0.2.128'
cargo build --locked --release --target wasm32-unknown-unknown --manifest-path "$crate/Cargo.toml"
wasm-bindgen "$crate/target/wasm32-unknown-unknown/release/muse_appflowy_realtime.wasm" \
  --target no-modules --no-modules-global muse_appflowy_realtime_wasm \
  --out-name muse_appflowy_realtime --no-typescript \
  --out-dir "$repo_root/packages/muse_appflowy_realtime/assets/wasm"
