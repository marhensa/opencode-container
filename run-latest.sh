#!/usr/bin/env bash
# Build the latest V2 image, then run it.
#
#   ./run-latest.sh --web ~/code/project
#   ./run-latest.sh ~/code/project
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd -P)"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  exec "$SCRIPT_DIR/run.sh" "$@"
fi

"$SCRIPT_DIR/build.sh"
exec "$SCRIPT_DIR/run.sh" "$@"
