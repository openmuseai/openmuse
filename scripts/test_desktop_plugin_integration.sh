#!/usr/bin/env bash
# Explicit integration target: requires the versioned producer bundle fixtures.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root/app/openmuse_host"
exec flutter test integration_test/devkit_workspace_cli_test.dart "$@"
