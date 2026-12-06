# OpenCode in Docker, sandboxed to one project

Runs [OpenCode](https://opencode.ai/docs/) inside a container with **one
project directory mounted**. The agent can read and write that directory, plus
the sandbox's own home in `./state`. Your real `~`, other repos, `~/.ssh`, and
the Docker socket are not visible.

This is damage control for the realistic failure: a model running a bad
`rm -rf`, `git reset --hard`, or a script with a wrong variable. It is not a
security boundary, and `./state` — sessions plus provider tokens — is inside
the blast radius.

## Quick start

```sh
# 1. build the image (once, and again to get the latest V2 release)
./build.sh

# 2. optional: provider keys + web password
[ -f .env ] || cp .env.example .env
$EDITOR .env

# 3. optional: git identity, so commits work
./bootstrap.sh "Your Name" "you@example.com"

# 4. run
./run.sh ~/code/my-project
```

On first use, run `/connect`, then `/models` and pick one. Credentials are
written to `./state`, so this is once, not per run.

macOS note: `id -g` is 20, which Debian already uses for `dialout`. The
Dockerfile reuses the existing group name, so the build succeeds. If it still
fails on a UID/GID collision, build without the `--build-arg` flags.

## Files

| File | Purpose |
| --- | --- |
| `Dockerfile` | V2 OpenCode binary + Debian tools (`git`, `bash`, `ssh`, `gh`, `bun`), non-root user |
| `build.sh` | Resolves the latest V2 release and builds the image |
| `run-latest.sh` | Builds the latest V2 image, then runs `run.sh` |
| `run.sh` | Builds the `docker run` invocation; TUI and `--web` modes |
| `bootstrap.sh` | One-time git identity (+ optional SSH key) in `state/` only |
| `github-login.sh` | One-time, account-wide GitHub login into `state/` |
| `.env.example` | Template: web password, host port, limits, auto-update, provider keys |
| `.env` | Your real config; gitignored |
| `.dockerignore` | Keeps `.env*`, `state/`, `.git`, and DB files out of the build context |
| `state/` | Container's home on your disk; created empty on first run |

## Requirements

- Docker (rootful or rootless on Linux; Docker Desktop on macOS/Windows)
- `bash` (on Windows: WSL2 or Git Bash, not PowerShell)
- `git` on the host, plus `ssh-keygen` if you use `./bootstrap.sh --ssh-key`
- `sqlite3` on the host if you want to back up the database
- `ss` (optional, used for the web-port preflight)
- Network access during `docker build` (packages, Bun, and OpenCode)

## Running the TUI

```sh
# from the setup folder (name the directory explicitly)
./run.sh ~/code/project

# from anywhere: the script locates its own state/ and .env
~/opencode/run.sh ~/code/project

# against the directory you are standing in
cd ~/code/project && ~/opencode/run.sh
```

Only the target argument is relative to your current directory; the script
finds the rest from its own path, so there is no need to `cd` first.
`--web` must be the first argument; anything after the directory is passed to
OpenCode.

To check for a newer V2 release and rebuild before running:

```sh
./run-latest.sh ~/code/project
```

Non-interactive, for scripts or CI:

```sh
./run.sh ~/code/project run --auto "explain this repository"
```

Without `--auto`, a non-interactive run stalls when the agent first wants to
run a shell command, because nobody can approve it. `deny` rules still apply
under `--auto`. Interactive sessions do not need it; you just approve.

To run a private server instead of the shared background service, set
`OPENCODE_STANDALONE=1` in `.env`. Optional; `--web` already uses `serve`.

`run.sh` refuses to mount:

- `/` or your home directory — that defeats the point.
- system directories such as `/etc`, `/usr`, `/var`, `/boot`, `/dev`, `/proc`,
  `/sys`, `/root`, and `/home`, plus `/run` except removable media under
  `/run/media`.
- host credential/config directories such as `~/.ssh`, `~/.config`, `~/.local`,
  `~/.gnupg`, `~/.aws`, `~/.kube`, and `~/.docker`.
- **This setup folder or any parent of it** — these contain `state/` (sessions
  and provider tokens) and `.env` (keys), which would become readable and
  writable inside the sandbox.

It also refuses an `OPENCODE_STATE_DIR` that contains this setup folder or sits
inside the target.

If you need to work on these scripts inside the sandbox, set
`OPENCODE_ALLOW_SETUP_DIR=1` and accept that exposure.

## Running the web UI

The web UI is served by the same OpenCode server. It needs a password,
because it is a browser-reachable endpoint:

```sh
[ -f .env ] || cp .env.example .env
$EDITOR .env       # set OPENCODE_PASSWORD, e.g. from: openssl rand -hex 24
./run.sh --web ~/code/project
```

`run.sh` prints the URL (port 8787 by default). Open it and log in as user
`opencode` with the password from `.env`.

Notes:

- Published on `127.0.0.1` **only** by default. To reach it from another
  machine, either tunnel over SSH, or change the bind address. The server
  process inside the container still listens on `0.0.0.0`, which is required
  for the port mapping. The `server listening on http://0.0.0.0:...` line from
  `serve` is the container-side listener; the URL to open is the one `run.sh`
  prints first.
- SSH tunnel (keeps loopback-only): `ssh -L 8787:127.0.0.1:8787 your-host`,
  then open `http://127.0.0.1:8787` locally.
- Tailnet access: set `OPENCODE_WEB_BIND` in `.env` to the Tailscale IP,
  e.g. `OPENCODE_WEB_BIND=100.x.y.z`, then open
  `http://100.x.y.z:8787` from another tailnet machine. Restrict who can
  reach it with Tailscale ACLs, and keep the password set.
- `OPENCODE_WEB_BIND=0.0.0.0` works but exposes every interface; only do that
  behind a firewall you trust.
- The port is checked before starting; if it is taken, set
  `OPENCODE_WEB_PORT` in `.env` (or the environment), and use the URL that
  `run.sh` prints.
- Web mode runs `opencode serve --hostname 0.0.0.0 --port 8787`. Pairing/QR
  (`opencode pair`) targets the shared background service, which `serve` does
  not use; password login is the path. Other clients attach with
  `opencode --server http://<host>:8787`.
- Runs in the foreground; Ctrl-C stops it.
- There is no TUI here, so add providers via the web UI's connect flow, or run
  a TUI once against the same project to use `/connect`; both use `./state`.

## State, sessions, credentials

`./state` is bind-mounted as the container's `$HOME`:

```
state/
├── .local/share/opencode/opencode.db   # sessions + all /connect accounts
├── .local/share/opencode/log/
└── .cache/opencode/
```

- It starts empty. It is the container's own database, not a copy of your
  host OpenCode state.
- V2 stores API keys and OAuth tokens in that SQLite DB, so a single
  `/connect` survives restarts.
- **`~` inside the container is `./state`.** So `rm -rf ~`, `rm -rf ~/.local`,
  or `cd /tmp/.. && rm -rf *` destroys sessions and every provider login.
  That is the one thing in the sandbox that is not in git.
- `rm -rf state` is a complete reset (sessions and logins gone).
- State is created `0700`. To back it up, copy with SQLite's backup, not `cp`
  while the server runs:

  ```sh
  sqlite3 state/.local/share/opencode/opencode.db \
    ".backup 'opencode-$(date +%F).db'"
  ```

- Override the location with `OPENCODE_STATE_DIR=/some/dir`. Point it at a
  dedicated directory, not at `$HOME` or `$HOME/.local/share/opencode`;
  `run.sh` refuses those.

Because the state directory is outside `$TARGET` (enforced: the setup folder
and its parents are refused as targets), it does not appear in the mounted
project, so `git status`, OpenCode snapshots, and `git clean` in that repo
cannot touch it.

## Git: commits and pushing

`git add`, `git commit`, and `git push` all work — `git` is in the image.
Set up **once**; everything persists in `state/`. Nothing is read from the
host's `~/.gitconfig`, `~/.ssh`, or credential helpers.

### Identity

```sh
./bootstrap.sh "Your Name" "you@example.com"
```

Writes `state/.gitconfig` only. Add `--ssh-key` if you want a per-repo deploy
key; otherwise use the GitHub login below.

### GitHub account login (device code)

One command:

```sh
./github-login.sh
```

It runs the device flow inside the container. `gh` prints a one-time code and
a URL (it cannot open a browser inside the container, so open the URL on the
host). The token is written to `state/.config/gh/hosts.yml`, and git's
credential helper is pointed at it. Every later run is already authenticated.

Re-running is harmless: it detects an existing login and just refreshes the
helper.

Then `git clone https://github.com/...`, `git pull`, and `git push` all work,
for every repository the account can reach.

If you need a plain shell in the sandbox for anything else:

```sh
./run.sh --shell ~/code/project
```

Caveats:

- The token is **account-wide**, not per repo, and the agent can read it
  inside the sandbox. That is the trade-off for not redoing setup.
- `--scopes` narrows what the token can do; `repo` alone covers private
  repos.
- `gh auth logout` clears it locally; revoke the token in GitHub settings too.

### Alternative: SSH deploy key (per repo)

Only if you specifically want per-repository keys. The quickest path is
`./bootstrap.sh --ssh-key`, which writes the key into `state/.ssh`. Or do it
manually inside the container:

```sh
ssh-keygen -t ed25519 -C "opencode-sandbox" -f "$HOME/.ssh/id_ed25519" -N ""
cat "$HOME/.ssh/id_ed25519.pub"
ssh-keyscan -H github.com >> "$HOME/.ssh/known_hosts"
git remote set-url origin git@github.com:you/project.git
```

Add the public key to that one repository as a deploy key with **write**
access. Repeat per repo. The private key persists in `state/.ssh/`, separate
from your host keys.

### Alternative: HTTPS token

```sh
git config --global credential.helper store
git push        # username + fine-grained token once
```

Stored in `state/.git-credentials` in plaintext. Works for every repo the
token is scoped to.

Push behavior follows OpenCode's normal permission defaults. To push
non-interactively, push from the shell above.

Other notes:

- `state/` now contains either a GitHub token or a private key, and the agent
  can read it. That is what makes push work without per-run setup; revoke the
  token or rotate the key if the sandbox is compromised.
- Do not mount `~/.ssh`, `~/.config/gh`, or forward `SSH_AUTH_SOCK`. Doing the
  login inside the container is what keeps this independent of the host.
- If git reports `dubious ownership on /workspace`, add
  `git config --global --add safe.directory /workspace`.

## What is isolated, and what is not

Inside the container:

- `$TARGET` → `/workspace`, read-write
- `./state` → `/home/dev`
- `./state/tmp` → `/tmp` (see the `/tmp` note below)

Everything else is the image. Your host home, `~/.config/opencode`,
`~/.local/share/opencode`, `~/.ssh`, `~/.aws`, cloud CLI configs, and
`/var/run/docker.sock` are not mounted.

`.env` is passed to the container as **environment variables** (`--env-file`),
so provider keys and `OPENCODE_PASSWORD` are readable by the agent via `env`,
on top of the DB in `state/`.

Hardening: `--cap-drop ALL`,
`--security-opt no-new-privileges`, pids and memory limits, no new privileges,
and a non-root user where Docker's UID mapping allows it. Change the limits with
`OPENCODE_MEMORY`, `OPENCODE_PIDS`, and optionally `OPENCODE_CPUS` in `.env`.

Project configuration is loaded normally: a repository's `opencode.json`,
`.opencode/`, plugins, MCP servers, custom `shell`, and agent definitions
behave as they do with a normal OpenCode install.

Limits worth knowing:

- **The project is still writable.** A stray command can destroy
  `/workspace`. That is what git and backups are for; the container only
  bounds *everything else*.
- **Writes into `/workspace` can affect your host later.** The agent can edit
  `.git/config`, `.git/hooks/*`, package scripts, or editor tasks, which will
  run as *you* the next time you use git or an editor on the host. After a run
  on an untrusted repo, check `git config --local --list` and `.git/hooks/`.
- **The container has network access**, and `state/` contains provider
  tokens. An agent that reads the DB can send them out. Containerization
  bounds filesystem damage, not exfiltration of secrets that are deliberately
  inside the sandbox. Scope or rotate tokens if that matters.
- **Host services on `0.0.0.0` are reachable** from the container, including
  your host's own OpenCode server if it is not bound to loopback. A service
  bound to `127.0.0.1` is not reachable.
- **Shared kernel.** Containers are namespaces, not a VM. On macOS/Windows
  Docker Desktop there is a VM boundary; on Linux there is not. For stronger
  isolation use gVisor or a microVM.
- **No ambient cloud credentials.** Bedrock profiles, Vertex ADC, and Azure
  CLI login do not exist in the container. Use API keys in `.env`.

## Permissions

No custom OpenCode config is mounted. OpenCode uses its normal defaults, and
project `opencode.json(c)`, `.opencode/`, plugins, MCP servers, agents, and
`AGENTS.md` load as usual.

The container still bounds the host: `/workspace` and `state/` are the only
writable bind mounts. A stray command can still destroy `/workspace`, which is
what git and backups are for.

## Layout on the host

```
~/opencode/
├── Dockerfile
├── build.sh
├── run-latest.sh
├── run.sh
├── bootstrap.sh
├── github-login.sh
├── .env.example
├── .env            # optional, gitignored
├── .dockerignore
├── state/          # container home, gitignored
└── README.md
```

## Troubleshooting

**`Failed to open library "/tmp/.bun-...so"`** — Bun extracts and `dlopen`s a
library from `/tmp`, and Docker mounts tmpfs `noexec`. That is why `run.sh`
bind-mounts `state/tmp` at `/tmp` instead of using a tmpfs. The same failure
returns if the setup folder itself is on a `noexec` filesystem. Keep the bind.

**`EACCES` writing `/workspace` or `/home/dev`** — UID mapping. Under
rootless Docker the host user maps to container root, so `run.sh` detects
rootless and runs the container as `0:0` automatically. On Docker Desktop the
host UID is used. If you built manually without `--build-arg UID/GID`,
`/home/dev` may not be writable; rebuild with `./build.sh`.

**`EACCES` on Fedora/RHEL only** — SELinux. Add `:z` to the bind mounts in
`run.sh`, or set the setup folder's context.

**`host port 8787 is already in use`** — set `OPENCODE_WEB_PORT` in `.env`.

**You need another tool inside** — add it to the `Dockerfile` and rebuild so it
persists. A runtime `apt-get install` in a `--shell` session works, but
disappears with the container.

**Sessions or logins disappeared** — check that `state/` still exists and was
not deleted; that directory *is* the account. There is no server-side copy.

**Updating OpenCode** — run `./build.sh`. It resolves the newest V2 release
from the V2 CLI package and builds that image. Back up `opencode.db` first.

To check automatically before running, either use:

```sh
./run-latest.sh --web ~/code/project
```

or set `OPENCODE_AUTO_UPDATE=1` in `.env`. `run.sh` then compares the built
image's `opencode.version` label with the newest V2 release and rebuilds only
when they differ.

Note: the upstream `ghcr.io/anomalyco/opencode:latest` image tag is V1. The
Dockerfile instead installs the V2 glibc binary from opencode.ai.
