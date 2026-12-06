#!/usr/bin/env bash
# One-time git setup for the sandbox.
#
#   ./bootstrap.sh                       # prompts for name and email
#   ./bootstrap.sh "Your Name" "you@x"   # non-interactive
#   ./bootstrap.sh --ssh-key "Your Name" "you@x"
#
# Writes only into ./state:
#   state/.gitconfig        git identity
#   state/.ssh/id_ed25519   a NEW deploy key (only with --ssh-key; never your
#                           host's ~/.ssh key)
#   state/.ssh/known_hosts  github.com host key (only with --ssh-key)
#
# It uses the host's git/ssh-keygen binaries, but does not read or modify
# ~/.gitconfig, ~/.ssh, or any host credential. Re-running is safe: an
# existing key is kept, identity is updated.
set -euo pipefail

WANT_SSH_KEY=0
if [[ "${1:-}" == "--ssh-key" ]]; then
  WANT_SSH_KEY=1
  shift
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd -P)"
STATE_DIR="${OPENCODE_STATE_DIR:-$SCRIPT_DIR/state}"
SSH_DIR="$STATE_DIR/.ssh"
KEY="$SSH_DIR/id_ed25519"
GITCONFIG="$STATE_DIR/.gitconfig"
SSH_HOST="${SSH_HOST:-github.com}"

command -v git >/dev/null 2>&1 || {
  echo "missing on host: git" >&2
  exit 1
}
if (( WANT_SSH_KEY )); then
  command -v ssh-keygen >/dev/null 2>&1 || {
    echo "missing on host: ssh-keygen" >&2
    exit 1
  }
fi

name="${1:-}"
email="${2:-}"

if [[ -z "$name" || -z "$email" ]]; then
  if [[ ! -t 0 ]]; then
    echo "usage: $0 [--ssh-key] \"Your Name\" \"you@example.com\"" >&2
    exit 1
  fi
  [[ -n "$name" ]] || read -r -p "git user.name:  " name
  [[ -n "$email" ]] || read -r -p "git user.email: " email
fi

if [[ -z "$name" || -z "$email" ]]; then
  echo "name and email are required" >&2
  exit 1
fi

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR" 2>/dev/null || true

git config --file "$GITCONFIG" user.name "$name"
git config --file "$GITCONFIG" user.email "$email"
chmod 600 "$GITCONFIG"

if (( WANT_SSH_KEY )); then
  mkdir -p "$SSH_DIR"
  chmod 700 "$SSH_DIR"

  if [[ -f "$KEY" ]]; then
    echo "keeping existing key: $KEY"
  else
    ssh-keygen -q -t ed25519 -C "opencode-sandbox" -f "$KEY" -N ""
  fi
  chmod 600 "$KEY"
  chmod 644 "$KEY.pub"

  if ! grep -qs "$SSH_HOST" "$SSH_DIR/known_hosts"; then
    if command -v ssh-keyscan >/dev/null 2>&1 &&
       ssh-keyscan -H "$SSH_HOST" >>"$SSH_DIR/known_hosts" 2>/dev/null; then
      chmod 644 "$SSH_DIR/known_hosts"
    else
      # Fall back to trust-on-first-use rather than failing the first push.
      git config --file "$GITCONFIG" core.sshCommand \
        "ssh -o StrictHostKeyChecking=accept-new"
    fi
  fi
fi

cat <<EOF

Done. Everything below persists in:
  $STATE_DIR

Identity:  $name <$email>
EOF

if (( WANT_SSH_KEY )); then
  cat <<EOF

Public key — add it to the repository as a deploy key with write access:

$(cat "$KEY.pub")

Then point the remote at SSH once, if it isn't already:

  git remote set-url origin git@$SSH_HOST:you/project.git
EOF
else
  cat <<EOF

No SSH key created. For account-wide GitHub access (all repos, no per-repo
keys), run:

  ./github-login.sh

For a per-repo deploy key instead:

  ./bootstrap.sh --ssh-key "$name" "$email"
EOF
fi

cat <<EOF

Prefer HTTPS? Then no key is needed. Inside the sandbox run:
  git config --global credential.helper store
  git push    # username + fine-grained token, saved to state/.git-credentials
EOF
