#!/usr/bin/env bash
# Trigger the Windows build on GitHub and follow it from a Mac or Linux shell.
#
# This is the gh-CLI twin of scripts/ci/remote-build-windows.ps1 (which uses the
# REST API directly for Windows machines that do not have gh). Both dispatch the
# same workflow: .github/workflows/windows-build.yml.
#
#   brew install gh && gh auth login      # once
#   ./scripts/ci/remote-build-windows.sh
#   ./scripts/ci/remote-build-windows.sh --ref main -f profile=debug
#   ./scripts/ci/remote-build-windows.sh --push
#
# Exits non-zero when the run fails, so it can gate a merge or a release job.
set -euo pipefail

REPOSITORY="${REPOSITORY:-openmuseai/openmuse}"
WORKFLOW="${WORKFLOW:-windows-build.yml}"
REF=""
PUSH=0
INPUTS=()

usage() {
  cat <<'EOF'
usage: remote-build-windows.sh [options] [-f key=value ...]

  --ref <branch>       branch or tag to build (default: current branch)
  --repo <owner/repo>  repository that hosts the workflow
  --workflow <file>    workflow file name (default: windows-build.yml)
  --push               git push the current branch first
  -f key=value         workflow_dispatch input (repeatable)
  -h, --help           this help

inputs the workflow accepts:
  profile            release | debug
  rust_targets       comma separated rustup targets
  client_repository  client submodule URL override (a fork)
  rebuild_closure    true | false
  skip_tests         true | false
  upload_portable    true | false
  retention_days     artifact retention in days
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref) REF="$2"; shift 2 ;;
    --repo) REPOSITORY="$2"; shift 2 ;;
    --workflow) WORKFLOW="$2"; shift 2 ;;
    --push) PUSH=1; shift ;;
    -f|--field) INPUTS+=("$2"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

command -v gh >/dev/null 2>&1 || { echo "gh is not installed: brew install gh" >&2; exit 1; }

# OPENMUSE_TOKEN is the variable this project standardises on; gh reads GH_TOKEN.
if [[ -z "${GH_TOKEN:-}" && -n "${OPENMUSE_TOKEN:-}" ]]; then
  export GH_TOKEN="$OPENMUSE_TOKEN"
fi
gh auth status >/dev/null 2>&1 || {
  echo "not logged in: gh auth login   (or export OPENMUSE_TOKEN=<PAT>)" >&2
  exit 1
}

if [[ -z "$REF" ]]; then
  REF="$(git rev-parse --abbrev-ref HEAD)"
  [[ "$REF" == "HEAD" ]] && { echo "detached HEAD: pass --ref <branch>" >&2; exit 1; }
fi

if [[ "$PUSH" == "1" ]]; then
  echo "==> git push origin $REF"
  git push origin "$REF"
fi

echo "==> dispatching $WORKFLOW on $REPOSITORY@$REF"
if [[ ${#INPUTS[@]} -gt 0 ]]; then
  gh workflow run "$WORKFLOW" --repo "$REPOSITORY" --ref "$REF" "${INPUTS[@]/#/-f }"
else
  gh workflow run "$WORKFLOW" --repo "$REPOSITORY" --ref "$REF"
fi

# The dispatch endpoint returns no run id, so poll for the newest run on the ref.
RUN_ID=""
for _ in $(seq 1 20); do
  sleep 3
  RUN_ID="$(gh run list --repo "$REPOSITORY" --workflow "$WORKFLOW" --branch "$REF" \
    --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || true)"
  [[ -n "$RUN_ID" && "$RUN_ID" != "null" ]] && break
done
[[ -n "$RUN_ID" && "$RUN_ID" != "null" ]] || { echo "the run did not appear" >&2; exit 1; }

echo "run: https://github.com/$REPOSITORY/actions/runs/$RUN_ID"
echo "==> watching (Ctrl-C to stop watching; the run keeps going)"
if gh run watch "$RUN_ID" --repo "$REPOSITORY" --exit-status; then
  echo "build succeeded"
  gh run view "$RUN_ID" --repo "$REPOSITORY" --json displayTitle,conclusion,url \
    --jq '"\(.displayTitle): \(.conclusion)\n\(.url)"'
else
  echo "build failed; failed step logs:" >&2
  gh run view "$RUN_ID" --repo "$REPOSITORY" --log-failed >&2 || true
  exit 1
fi
