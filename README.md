# Unsloth multi-user server setup for Artix Linux

`install-unsloth.sh` installs a shared [Unsloth](https://unsloth.ai) Python
environment, service account, shared model cache, and local Studio helpers.
It does not configure an init service, modify `.bashrc`, or install anything in
`/usr/local/bin`.

## Prerequisites

- **Artix Linux** (or any Arch-based distro with pacman, no systemd requirement)
- `uv` (Python package manager), executable by the service account. Install it
  somewhere accessible, not inside a private user's home directory.
- Python 3.12+ (the script requests 3.12 through `uv` by default)
- Root access; a supported GPU/driver setup for your chosen Unsloth version

## Install

```bash
sudo bash install-unsloth.sh
# Unattended, with custom locations:
sudo env UNSLOTH_DIR=/srv/unsloth MODELS_DIR=/srv/unsloth-models \
  UV_BIN=/usr/bin/uv bash install-unsloth.sh --yes
```

Critical steps ask for confirmation; declining exits with status 1. Use `--yes`
or `CONFIRM=0` to disable prompts. Progress is printed after each stage. Failure
stops the installation but does not roll back completed steps.

The installer performs a full pacman upgrade (avoiding Arch partial upgrades),
creates the service account using `useradd --system -U`, installs and verifies
Unsloth in a virtual environment, and generates the helpers. Existing accounts
must have the configured installation directory as their home. An existing
virtual environment is reused; reruns reinstall the requested package and
replace helpers, but preserve the password.

## Configuration

Set these environment variables with `sudo env NAME=value ...`:

| Variable | Default | Purpose |
| --- | --- | --- |
| `UNSLOTH_DIR` | `/opt/unsloth` | Installation and service account home |
| `MODELS_DIR` | `/opt/unsloth-models` | Shared Hugging Face model cache |
| `UNSLOTH_USER` | `unsloth` | Service username; a same-named group is created automatically |
| `UNSLOTH_SHELL` | `/bin/bash` | Shell for a new service account |
| `PYTHON_VERSION` | `3.12` | Python requested when creating the venv |
| `UNSLOTH_PACKAGE` | `unsloth` | Package specifier, optionally version-pinned |
| `TORCH_BACKEND` | `auto` | uv PyTorch backend selection |
| `UV_BIN` | Discovered from `PATH` | Absolute path to uv |
| `SERVER_MODULE` | `unsloth.studio.server` | Studio Python module from the setup guide |
| `BIND_ADDRESS` | `127.0.0.1` | Server listening address |
| `PORT` | `8000` | Server port |
| `WORKSPACE_RELATIVE` | `.local/share/unsloth` | Workspace path relative to each user's home |
| `INSTALL_SYSTEM_PACKAGES` | `1` | Set to `0` to manage dependencies yourself |
| `SYSTEM_PACKAGES` | See script | Whitespace-separated pacman package list |
| `CONFIRM` | `1` | Confirm critical steps; `--yes` sets `0` |
| `START_SERVER` | `0` | Request background startup; `--start` sets `1` |

Arch package names replace the Debian-style names in the original guide. Adjust
`SYSTEM_PACKAGES` for your distribution if needed.

## Use

Each user can explicitly source the installation's helper:

```bash
source /opt/unsloth/env.sh
cd "$UNSLOTH_WORKSPACE"
```

This activates the shared venv and creates `~/.local/share/unsloth` by default.
Set `UNSLOTH_WORKSPACE` before sourcing to override it for an individual user.
`HF_HOME` stays in each user's workspace so Hugging Face credentials are not
shared; `HF_HUB_CACHE` points to the shared models directory.

Start Studio as the service account, not as an ordinary user:

```bash
sudo -u unsloth -- /opt/unsloth/start-server.sh
# In another terminal (checks HTTP reachability, not model readiness):
curl --fail http://127.0.0.1:8000/
```

**Version caveat:** the provided setup guide uses
`python -m unsloth.studio.server --secure -H ADDRESS:PORT --password PASSWORD`.
The helper retains that interface; it is not guaranteed to exist in every
Unsloth release. Check your installed Studio documentation and adjust
`SERVER_MODULE` and/or `start-server.sh` accordingly. Installation does not
start Studio by default or claim that model CLI commands from the guide work.
With `--start`, logs go to `logs/server.log` and the launch PID to
`studio/server.pid`; startup is not a health check or an init service.

## Permissions and access

- The generated password uses `openssl rand -base64 32` and is saved in
  `/opt/unsloth/.pass`, service-owned with mode `600`. It is never printed.
  Read it as root when needed. The guide's CLI passes it as an argument, so it
  may be visible to processes permitted to inspect the server's command line.
- The installation directory is `755` so users can source helpers and use the
  venv. Logs and Studio state are `700`; the password is private.
- Shared models are root-owned, service-group-owned, mode `2775`. Ordinary
  users can read public models; only root and service-group members can write.
  To permit a trusted user to download into the cache, explicitly run
  `sudo usermod -aG unsloth USERNAME`, then have them log in again. Treat these
  writers as trusted: they can modify shared model artifacts. Existing cache
  contents are not recursively re-permissioned, and downloads may need
  administrator permission adjustments for collaborative writes.
- `127.0.0.1` is **loopback-only**, not LAN access. Remote users can use an SSH
  tunnel (`ssh -L 8000:127.0.0.1:8000 user@server`). Do not expose the listener
  to the LAN or Internet without appropriate authentication, TLS and firewall
  controls. The script does not implement Studio registration or multi-user
  authorization; those depend on the installed Studio release.


