#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
mobile="$repo_root/app/openmuse_mobile"
npm --prefix "$mobile/test/support/html_runtime" ci --ignore-scripts --no-audit --no-fund
cd "$mobile"
exec flutter test "$@"
