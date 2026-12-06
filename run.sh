#!/usr/bin/env bash
# Run OpenCode against one directory, sandboxed to that directory.
#
#   ./run.sh                     # TUI, current directory
#   ./run.sh <dir>               # TUI, <dir>
#   ./run.sh --web <dir>         # web UI only, http://127.0.0.1:8787
#   ./run.sh --shell <dir>       # shell inside the sandbox
#   ./run.sh <dir> run "prompt"  # one-shot
#
# Only <dir> is mounted as a project. Your home, other repos, ~/.ssh and the
# Docker socket are not visible. Sessions and /connect accounts live next to
# this script in state/, which IS writable by the agent: `rm -rf ~` inside the
# container wipes sessions and provider logins.
set -euo pipefail

usage() {
  cat <<'EOF'
usage: run.sh [--web | --shell] [--] [directory] [opencode arguments...]

  directory        defaults to the current directory
  --web            serve the web UI instead of the TUI
  --shell          open a shell inside the sandbox instead of the TUI
  --                end option parsing
  -h, --help       show this help

examples:
  ./run.sh ~/code/project
  ./run.sh --web ~/code/project
  ./run.sh --shell ~/code/project
  ./run.sh ~/code/project run "explain this repository"
EOF
}

WEB=0
SHELL_MODE=0
while (( $# )); do
  case "$1" in
    --web) WEB=1; shift ;;
    --shell) SHELL_MODE=1; shift ;;
    --) shift; break ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "unknown option: $1 (use -- before a directory starting with -)" >&2; exit 2 ;;
    *) break ;;
  esac
done

if (( WEB && SHELL_MODE )); then
  echo "choose one of --web or --shell" >&2
  exit 2
fi

if (( $# )); then
  if ! TARGET="$(cd -- "$1" 2>/dev/null && pwd -P)"; then
    echo "no such directory: $1" >&2
    exit 1
  fi
  shift
else
  TARGET="$(pwd -P)"
fi

IMAGE="opencode-container:latest"

# Resolve this script's real directory, following symlinks (portable, no
# readlink -f), so a launcher symlink on PATH cannot silently drop the config.
src="$0"
while [[ -L "$src" ]]; do
  src_dir="$(cd -P -- "$(dirname -- "$src")" && pwd)"
  src="$(readlink -- "$src")"
  case "$src" in
    /*) ;;
    *) src="$src_dir/$src" ;;
  esac
done
SCRIPT_DIR="$(cd -P -- "$(dirname -- "$src")" && pwd)"

ENV_FILE="${OPENCODE_ENV_FILE:-$SCRIPT_DIR/.env}"

# .env is data, not shell: read only the keys this script needs. Everything
# else in it (provider keys) is handed to Docker with --env-file.
env_get() {
  [[ -f "$ENV_FILE" ]] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 | tr -d '\r'
}

latest_v2_version() {
  curl -fsSL --max-time 10 https://registry.npmjs.org/@opencode/cli/latest 2>/dev/null |
    grep -o '"version":"[^"]*"' | head -n 1 | cut -d'"' -f4
}

latest_bun_version() {
  curl -fsSL --max-time 10 https://api.github.com/repos/oven-sh/bun/releases/latest 2>/dev/null |
    sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 |
    sed 's/^bun-v//; s/^v//'
}

image_opencode_version() {
  docker image inspect "$IMAGE" \
    --format '{{index .Config.Labels "opencode.version"}}' 2>/dev/null || true
}

image_bun_version() {
  docker image inspect "$IMAGE" \
    --format '{{index .Config.Labels "opencode.bun.version"}}' 2>/dev/null || true
}

WEB_PORT="${OPENCODE_WEB_PORT:-$(env_get OPENCODE_WEB_PORT)}"
WEB_PORT="${WEB_PORT:-8787}"
WEB_CONTAINER_PORT="${OPENCODE_WEB_CONTAINER_PORT:-8787}"

case "$WEB_PORT" in
  '' | *[!0-9]*) echo "invalid OPENCODE_WEB_PORT: $WEB_PORT" >&2; exit 1 ;;
esac
case "$WEB_CONTAINER_PORT" in
  '' | *[!0-9]*) echo "invalid OPENCODE_WEB_CONTAINER_PORT: $WEB_CONTAINER_PORT" >&2; exit 1 ;;
esac
WEB_BIND="${OPENCODE_WEB_BIND:-$(env_get OPENCODE_WEB_BIND)}"
WEB_BIND="${WEB_BIND:-127.0.0.1}"
OPENCODE_PASSWORD="${OPENCODE_PASSWORD:-$(env_get OPENCODE_PASSWORD)}"
ALLOW_SETUP_DIR="${OPENCODE_ALLOW_SETUP_DIR:-$(env_get OPENCODE_ALLOW_SETUP_DIR)}"
STATE_OPT="${OPENCODE_STATE_DIR:-$(env_get OPENCODE_STATE_DIR)}"
MEMORY="${OPENCODE_MEMORY:-$(env_get OPENCODE_MEMORY)}"
MEMORY="${MEMORY:-4g}"
PIDS="${OPENCODE_PIDS:-$(env_get OPENCODE_PIDS)}"
PIDS="${PIDS:-512}"
CPUS="${OPENCODE_CPUS:-$(env_get OPENCODE_CPUS)}"
STANDALONE="${OPENCODE_STANDALONE:-$(env_get OPENCODE_STANDALONE)}"
AUTO_UPDATE="${OPENCODE_AUTO_UPDATE:-$(env_get OPENCODE_AUTO_UPDATE)}"

case "$TARGET" in
  / | "$HOME" | /home | /root | /root/* | \
  /etc | /etc/* | /usr | /usr/* | /var | /var/* | /boot | /boot/* | \
  /dev | /dev/* | /proc | /proc/* | /sys | /sys/* | /run)
    echo "refusing to mount $TARGET: point this at a project directory" >&2
    exit 1
    ;;
esac
# Removable media is often under /run/media; allow that, not the rest of /run.
case "$TARGET" in
  /run/*)
    case "$TARGET" in
      /run/media/*) ;;
      *)
        echo "refusing to mount $TARGET: point this at a project directory" >&2
        exit 1
        ;;
    esac
    ;;
esac

# A project that is really a host credential/config directory is a footgun.
case "$TARGET/" in
  "$HOME"/.ssh/* | "$HOME"/.gnupg/* | "$HOME"/.aws/* | "$HOME"/.kube/* | \
  "$HOME"/.docker/* | "$HOME"/.config/* | "$HOME"/.local/* | \
  "$HOME"/.password-store/*)
    echo "refusing to mount $TARGET: it is a host credential/config directory" >&2
    exit 1
    ;;
esac

# Refuse any target that contains this setup folder, not just the exact path.
# Otherwise `./run.sh ..` would expose state/, .env, and config/ inside
# /workspace, and would double-mount state/ writable.
if [[ "${ALLOW_SETUP_DIR:-0}" != "1" ]]; then
  case "$SCRIPT_DIR/" in
    "$TARGET"/*)
      echo "refusing to mount $TARGET: it contains the setup folder" >&2
      echo "  $SCRIPT_DIR holds state/ (sessions, tokens) and .env." >&2
      echo "  Point at a project directory, or set OPENCODE_ALLOW_SETUP_DIR=1." >&2
      exit 1
      ;;
  esac
fi

# Rootless Docker maps the host uid to container root, so a non-root container
# user loses access to the bind mount. Podman uses keep-id instead.
UID_ARG="$(id -u):$(id -g)"
PODMAN=0
if docker --version 2>/dev/null | grep -qi podman; then
  PODMAN=1
else
  security_opts="$(docker info --format '{{json .SecurityOptions}}' 2>/dev/null || true)"
  case "$security_opts" in
    *rootless*) UID_ARG="0:0" ;;
  esac
fi

# State is a plain host directory, mounted as the container's home.
STATE_DIR="${STATE_OPT:-$SCRIPT_DIR/state}"
case "$STATE_DIR" in
  /*) ;;
  *) STATE_DIR="$PWD/$STATE_DIR" ;;
esac
case "$STATE_DIR" in
  / | "$HOME" | "$HOME/.local/share/opencode" | "$HOME/.config/opencode")
    echo "refusing OPENCODE_STATE_DIR=$STATE_DIR" >&2
    echo "  use a dedicated directory, not the host's own OpenCode data" >&2
    exit 1
    ;;
esac
mkdir -p "$STATE_DIR"
STATE_DIR="$(cd -- "$STATE_DIR" && pwd -P)"

# Re-check after resolving symlinks, before touching any modes.
case "$STATE_DIR" in
  / | "$HOME" | "$HOME/.local/share/opencode" | "$HOME/.config/opencode")
    echo "refusing OPENCODE_STATE_DIR=$STATE_DIR" >&2
    echo "  use a dedicated directory, not the host's own OpenCode data" >&2
    exit 1
    ;;
esac
# State must not expose this setup folder, and must not sit inside the project.
case "$SCRIPT_DIR/" in
  "$STATE_DIR"/*)
    echo "refusing OPENCODE_STATE_DIR=$STATE_DIR: it contains the setup folder" >&2
    exit 1
    ;;
esac
case "$STATE_DIR/" in
  "$TARGET"/*)
    echo "refusing OPENCODE_STATE_DIR=$STATE_DIR: it is inside the target" >&2
    exit 1
    ;;
esac

chmod 700 "$STATE_DIR" 2>/dev/null || true

# A symlink planted by the agent would make host-side mkdir/touch follow it.
for sub in .config .ssh; do
  if [[ -L "$STATE_DIR/$sub" ]]; then
    echo "refusing symlinked state path: $STATE_DIR/$sub" >&2
    exit 1
  fi
done

SCRATCH_DIR="$STATE_DIR/tmp"
mkdir -p "$STATE_DIR/.local/share/opencode" \
         "$STATE_DIR/.local/state/opencode" \
         "$STATE_DIR/.cache/opencode"
mkdir -p "$SCRATCH_DIR"
chmod 1777 "$SCRATCH_DIR" 2>/dev/null || true

if (( WEB )); then
  case "$WEB_PORT" in
    0) ;; # Docker picks a random host port; the printed URL is approximate.
    *)
      if command -v ss >/dev/null 2>&1 &&
         ss -ltnH 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)${WEB_PORT}$"; then
        echo "host port ${WEB_PORT} is already in use; set OPENCODE_WEB_PORT" >&2
        exit 1
      fi
      ;;
  esac

  if [[ -z "$OPENCODE_PASSWORD" ]]; then
    echo "OPENCODE_PASSWORD is not set." >&2
    echo "  cp \"$SCRIPT_DIR/.env.example\" \"$ENV_FILE\"   # then edit it" >&2
    exit 1
  fi
  if [[ "$OPENCODE_PASSWORD" == "change-me-to-a-long-random-string" ]]; then
    echo "OPENCODE_PASSWORD is still the placeholder; edit $ENV_FILE" >&2
    exit 1
  fi
  export OPENCODE_PASSWORD
fi

if [[ "${AUTO_UPDATE:-0}" == "1" || "${AUTO_UPDATE:-0}" == "true" ]]; then
  latest_oc="$(latest_v2_version || true)"
  case "$latest_oc" in
    2.*) ;;
    *)
      echo "warning: could not resolve the latest OpenCode V2 version; using $IMAGE" >&2
      latest_oc=""
      ;;
  esac

  latest_bun="$(latest_bun_version || true)"
  case "$latest_bun" in
    [0-9]*) ;;
    *)
      echo "warning: could not resolve the latest Bun version; using $IMAGE" >&2
      latest_bun=""
      ;;
  esac

  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "image $IMAGE missing; building it..." >&2
    "$SCRIPT_DIR/build.sh"
  else
    current_oc="$(image_opencode_version)"
    current_bun="$(image_bun_version)"
    need_build=0
    if [[ -n "$latest_oc" && "$latest_oc" != "$current_oc" ]]; then
      echo "OpenCode update: ${current_oc:-unknown} -> $latest_oc" >&2
      need_build=1
    fi
    if [[ -n "$latest_bun" && "$latest_bun" != "$current_bun" ]]; then
      echo "Bun update: ${current_bun:-unknown} -> $latest_bun" >&2
      need_build=1
    fi
    if (( need_build )); then
      "$SCRIPT_DIR/build.sh"
    else
      echo "OpenCode ${current_oc:-unknown} and Bun ${current_bun:-unknown} are up to date" >&2
    fi
  fi
elif ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "image $IMAGE not found. Build it first:" >&2
  echo "  \"$SCRIPT_DIR/build.sh\"" >&2
  exit 1
fi

slug="$(printf '%s' "$(basename -- "$TARGET")" | tr -c 'A-Za-z0-9_.-' '-')"
slug="${slug#[-.]}"
slug="${slug:-project}"

args=(
  run --rm --init
  --name "opencode-${slug}-$$"
  --user "$UID_ARG"
  # A host bind, not a tmpfs: Docker mounts tmpfs noexec, and Bun dlopens a
  # library from /tmp at startup.
  -v "$SCRATCH_DIR:/tmp"
  --cap-drop ALL
  --security-opt no-new-privileges
  --pids-limit "$PIDS"
  --memory "$MEMORY"
  -v "$TARGET:/workspace"
  -v "$STATE_DIR:/home/dev"
  # Pin every path to the mounted state dir. Needed under rootless Docker,
  # where the container runs as root and may otherwise resolve to /root.
  -e HOME=/home/dev
  -e XDG_CONFIG_HOME=/home/dev/.config
  -e XDG_DATA_HOME=/home/dev/.local/share
  -e XDG_STATE_HOME=/home/dev/.local/state
  -e XDG_CACHE_HOME=/home/dev/.cache
  -e OPENCODE_DB=/home/dev/.local/share/opencode/opencode.db
  # The image is rebuilt for updates; don't let the container self-update.
  -e OPENCODE_DISABLE_AUTOUPDATE=1
  -w /workspace
)

if [[ -n "${CPUS:-}" ]]; then
  args+=(--cpus "$CPUS")
fi

# Podman on Fedora: keep the host UID and disable SELinux labeling.
if (( PODMAN )); then
  args+=(--userns=keep-id --security-opt label=disable)
fi

# Keep the TUI working, but still allow scripting without a terminal.
if (( ! WEB )) && [[ -t 0 && -t 1 ]]; then
  args+=(-it)
fi

if (( SHELL_MODE )); then
  args+=(--entrypoint bash)
fi

if (( WEB )); then
  args+=(-p "${WEB_BIND}:${WEB_PORT}:${WEB_CONTAINER_PORT}" -e OPENCODE_PASSWORD)
fi

# Same file goes into the container: provider keys and the web password.
if [[ -f "$ENV_FILE" ]]; then
  args+=(--env-file "$ENV_FILE")
fi
# shellcheck disable=SC2206
if [[ -n "${OPENCODE_ARGS:-}" ]]; then
  args+=(${OPENCODE_ARGS})
fi

if (( WEB )); then
  url_host="$WEB_BIND"
  [[ "$url_host" == "0.0.0.0" ]] && url_host="127.0.0.1"
  echo "web UI:    http://${url_host}:${WEB_PORT}"
  echo "login:     opencode / the OPENCODE_PASSWORD in .env"
  echo "host bind: ${WEB_BIND}:${WEB_PORT} (set OPENCODE_WEB_BIND to change)"
  echo "container: 0.0.0.0:${WEB_CONTAINER_PORT} (Docker forwards it to the host bind)"
  echo "note:      the server's own 0.0.0.0 line is container-side, not the URL above"
  if (( $# == 0 )); then
    set -- serve --hostname 0.0.0.0 --port "$WEB_CONTAINER_PORT"
  fi
fi

# Optional: run a private server instead of the shared background service.
if [[ "${STANDALONE:-0}" == "1" || "${STANDALONE:-0}" == "true" ]] &&
   (( ! WEB && ! SHELL_MODE )); then
  set -- --standalone "$@"
fi

exec docker "${args[@]}" "$IMAGE" "$@"
