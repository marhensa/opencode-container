#!/usr/bin/env bash
# One-time, account-wide GitHub login for the sandbox.
#
# Runs the device-code flow inside the container and stores the token in
# ./state, so every project is authenticated afterwards. No per-repo keys.
#
#   ./github-login.sh
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd -P)"
ENV_FILE="${OPENCODE_ENV_FILE:-$SCRIPT_DIR/.env}"

env_get() {
  [[ -f "$ENV_FILE" ]] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 | tr -d '\r'
}

STATE_DIR="${OPENCODE_STATE_DIR:-$(env_get OPENCODE_STATE_DIR)}"
STATE_DIR="${STATE_DIR:-$SCRIPT_DIR/state}"
case "$STATE_DIR" in
  /*) ;;
  *) STATE_DIR="$PWD/$STATE_DIR" ;;
esac
mkdir -p "$STATE_DIR"
STATE_DIR="$(cd -- "$STATE_DIR" && pwd -P)"
chmod 700 "$STATE_DIR" 2>/dev/null || true

if [[ ! -t 0 || ! -t 1 ]]; then
  echo "github-login.sh needs an interactive terminal" >&2
  exit 1
fi

# A throwaway directory to satisfy run.sh's project argument; the login does
# not touch it.
WORK="$STATE_DIR/workspace"
mkdir -p "$WORK"

exec "$SCRIPT_DIR/run.sh" --shell "$WORK" -c '
set -e
if gh auth status --hostname github.com >/dev/null 2>&1; then
  echo "Already logged in to github.com."
else
  gh auth login --hostname github.com --git-protocol https --web
fi
gh auth setup-git
echo
gh auth status
echo
echo "Done. git clone/pull/push work for every repo this account can reach."
'
