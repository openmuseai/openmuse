#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
python3 "$repo_root/scripts/ci/prepare-smart-document.py" --fetch
mobile="$repo_root/app/openmuse_mobile"
npm --prefix "$mobile/test/support/html_runtime" ci --ignore-scripts --no-audit --no-fund
cd "$mobile"
exec flutter test "$@"
