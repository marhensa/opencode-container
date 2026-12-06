#!/usr/bin/env bash
# Build the sandbox image from the latest V2 OpenCode release.
#
# The ghcr.io/anomalyco/opencode:latest tag is V1. Resolve the V2 version from
# the V2 CLI package instead, then build that image.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd -P)"

VERSION="$(curl -fsSL https://registry.npmjs.org/@opencode/cli/latest |
  grep -o '"version":"[^"]*"' | head -n 1 | cut -d'"' -f4)"
case "$VERSION" in
  2.*) ;;
  *) echo "could not resolve latest V2 version (got: ${VERSION:-empty})" >&2; exit 1 ;;
esac

BUN_VERSION="$(curl -fsSL https://api.github.com/repos/oven-sh/bun/releases/latest |
  sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
BUN_VERSION="${BUN_VERSION#bun-v}"
BUN_VERSION="${BUN_VERSION#v}"
case "$BUN_VERSION" in
  [0-9]*) ;;
  *) echo "could not resolve latest Bun version (got: ${BUN_VERSION:-empty})" >&2; exit 1 ;;
esac

docker build --pull \
  --build-arg UID="$(id -u)" \
  --build-arg GID="$(id -g)" \
  --build-arg "OPENCODE_VERSION=${VERSION}" \
  --build-arg "BUN_VERSION=${BUN_VERSION}" \
  --label "opencode.version=${VERSION}" \
  --label "opencode.bun.version=${BUN_VERSION}" \
  -t opencode-container:latest \
  "$SCRIPT_DIR"

echo "built opencode-container:latest from OpenCode ${VERSION}"
