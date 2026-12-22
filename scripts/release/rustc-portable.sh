#!/bin/bash
# Preserve target-specific linker flags set by the NDK and CargoKit.
set -eu
exec "$@" "--remap-path-prefix=$HOME=/builder" \
  "--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/deps" \
  "--remap-path-prefix=${RUSTUP_HOME:-$HOME/.rustup}=/toolchain" \
  "--remap-path-prefix=${PUB_CACHE:-$HOME/.pub-cache}=/pub" \
  "--remap-path-prefix=$PWD=/src"
