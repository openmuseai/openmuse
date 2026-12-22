#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${OPENMUSE_PRIVATE_DOCUMENT_SOURCE:-}" ]]; then
  python3 "$repo_root/scripts/ci/prepare-smart-document.py" --source "$OPENMUSE_PRIVATE_DOCUMENT_SOURCE"
else
  python3 "$repo_root/scripts/ci/prepare-smart-document.py" --fetch
fi
mobile="$repo_root/app/openmuse_mobile"
npm --prefix "$mobile/test/support/html_runtime" ci --ignore-scripts --no-audit --no-fund
cd "$mobile"
exec flutter test "$@"
