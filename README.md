# Unsloth multi-user server setup for Artix Linux

`install-unsloth.sh` installs a shared [Unsloth](https://unsloth.ai) Python
environment, service account, shared model cache, and local Studio helpers.
It writes a dinit service when `/etc/dinit.d` exists and a Desktop wrapper next
to `Unsloth-Desktop-Linux.AppImage` when that executable is found in `PATH`.
It does not explicitly modify `.bashrc` or install helpers in `/usr/local/bin`
(unless that is where the AppImage is located).

## Prerequisites

- **Artix Linux** (or any Arch-based distro with pacman, no systemd requirement)
- `uv` (Python package manager), executable by the service account. Install it
  somewhere accessible, not inside a private user's home directory.
- Python 3.12 is requested through `uv` by default
- Root access; a supported GPU/driver setup for your chosen Unsloth version
- `dash`, used by the generated dinit control helper and its syntax check
- For service management: dinit with `/etc/dinit.d`, `dinitctl`, and a
  `network.target` service. The generated control helper uses `dash`.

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
creates the service account using `useradd --system -U`, runs the official
installer as that account, and generates the helpers. Existing accounts must
have the configured installation directory as their home. Upstream manages
`/opt/unsloth/studio/unsloth_studio`; reruns preserve our password file. The old
`/opt/unsloth/venv` is left untouched and is no longer used by the helpers.

## Official installer and AMD GPUs

GPU detection, PyTorch/ROCm selection, dependency versions and Studio setup are
delegated to https://unsloth.ai/install.sh; support depends on the downloaded
upstream version and your hardware. The wrapper adds the service account to
existing `render` and `video` groups. Check `/dev/kfd` and `/dev/dri/render*`
access if GPU detection fails.

To retry after the old dependency failures without repeating the pacman step:

```bash
sudo env INSTALL_SYSTEM_PACKAGES=0 bash install-unsloth.sh
```

The official script is downloaded over HTTPS and executed as the service
account, not root. It can download and execute further upstream components.
For review/reproducibility, set `UNSLOTH_INSTALLER_FILE` to a reviewed local copy;
this pins the entry script, not all its downloads. Custom Studio-root mode
avoids upstream shell-profile PATH appends. Autostart, systemd and launchd
installation are disabled; no public tunnel is requested by our start helper.

Upstream environment options are inherited. For example, if needed:

```bash
sudo env INSTALL_SYSTEM_PACKAGES=0 UNSLOTH_FORCE_ROCM_TORCH=1 \
  UNSLOTH_ROCM_GFX_ARCH=gfx1032 bash install-unsloth.sh
```

Prefer automatic detection first. Do not blindly set `HSA_OVERRIDE_GFX_VERSION`:
it can contradict the real-architecture kernels selected by upstream. Runtime
overrides, if necessary, must also be supplied when starting the server.
Installation verification checks Studio completeness, not GPU readiness.

## Configuration

Set these environment variables with `sudo env NAME=value ...`:

| Variable | Default | Purpose |
| --- | --- | --- |
| `UNSLOTH_DIR` | `/opt/unsloth` | Installation and service account home |
| `MODELS_DIR` | `/opt/ai-models/hf` | Shared Hugging Face model cache |
| `MODELS_GROUP` | `ai-models` | Shared model writers group; reused if present, otherwise created as a system group |
| `UNSLOTH_USER` | `unsloth` | Service username; a same-named primary group is created for a new account |
| `UNSLOTH_SHELL` | `/bin/bash` | Shell for a new service account |
| `PYTHON_VERSION` | `3.12` | Python requested when creating the venv |
| `UNSLOTH_INSTALLER_URL` | `https://unsloth.ai/install.sh` | HTTPS installer source |
| `UNSLOTH_INSTALLER_FILE` | Empty | Reviewed local installer; takes precedence over URL |
| `UV_BIN` | Discovered from `PATH` | Absolute path to uv |
| `BIND_ADDRESS` | `127.0.0.1` | Embedded server default; can be overridden at launch |
| `PORT` | `8000` | Embedded server default; can be overridden at launch |
| `WORKSPACE_RELATIVE` | `.local/share/unsloth` | Desktop workspace path relative to each user's home |
| `INSTALL_SYSTEM_PACKAGES` | `1` | Set to `0` to manage dependencies yourself |
| `SYSTEM_PACKAGES` | See script | Whitespace-separated pacman package list |
| `CONFIRM` | `1` | Confirm critical steps; `--yes` sets `0` |

Arch package names replace the Debian-style names in the original guide. Adjust
`SYSTEM_PACKAGES` for your distribution if needed.

## Use

The script generates these helpers under `UNSLOTH_DIR`:

- `start-server.sh`: service-account-only Studio launcher, executable and
  root-owned. It activates the shared venv and sets `HF_HUB_CACHE`.
- `unsloth-studio-dinit`: `start`, `stop`, and `restart` wrapper for `dinitctl`.
  Start and stop are idempotent; restart also starts an already-stopped service.
  Invalid or missing actions print usage and exit with status 1.

There is no generated `env.sh`. If `Unsloth-Desktop-Linux.AppImage` is found in
`PATH`, the script also writes `unsloth-desktop` beside it. That wrapper sets
`HF_HUB_CACHE` to the shared cache and `HF_HOME` to
`$UNSLOTH_WORKSPACE/huggingface`, defaulting the workspace to
`~/.local/share/unsloth` (or the configured `WORKSPACE_RELATIVE`). It does not
activate the shared venv. All generated helpers are root-owned and executable
(mode `755`), and their syntax is checked during installation. If the AppImage
is absent, the optional wrapper is skipped without failing installation.

Start Studio as the service account, not as an ordinary user:

```bash
sudo -u unsloth -- /opt/unsloth/start-server.sh
# In another terminal (checks HTTP reachability, not model readiness):
curl --fail http://127.0.0.1:8000/
```

The launcher invokes `unsloth studio -H ADDRESS -p PORT --no-cloudflare` and
forwards additional arguments. It supplies `UNSLOTH_STUDIO_PASSWORD`
through the environment when `studio/auth/auth.db` is not readable, rather than
passing a `--password` argument. Set `BIND_ADDRESS` and `PORT` in the launch
environment for overrides; installation-time values are embedded as defaults.
The service uses `studio/huggingface` for `HF_HOME`. If a readable
`/opt/unsloth/.hf_token` exists, its contents are exported as `HF_TOKEN`;
otherwise an inherited token is preserved. The installer does not create this
optional file. If you create it, make it service-owned with mode `600`.

When `/etc/dinit.d` exists, the installer writes
`/etc/dinit.d/unsloth-studio`, with a process service running the start helper,
depending on `network.target`, and logging to `/var/log/dinit/unsloth-studio`.
It creates `/var/log/dinit` as a root-owned directory with mode `755` and writes
the service definition root-owned with mode `644`. It uses `UNSLOTH_USER` for
`run-as`. It does not enable the service or start it.
If `/etc/dinit.d` is missing, it prints a warning and skips the service file.
Manage it with:

```bash
sudo /opt/unsloth/unsloth-studio-dinit start
sudo /opt/unsloth/unsloth-studio-dinit stop
sudo /opt/unsloth/unsloth-studio-dinit restart
```

Only `--yes` and `--help`/`-h` are supported installer options. `--start` is not
supported; `START_SERVER`, `UNSLOTH_PACKAGE`, `TORCH_BACKEND`, and `SERVER_MODULE`
do not control installation or startup.

Existing launcher, dinit control helper, service definition, and Desktop wrapper
files require confirmation before replacement (unless `--yes`/`CONFIRM=0` is
used). Symlink outputs and non-regular existing outputs are refused. The dinit
log directory and log file are also checked for symlinks. Installation is not
transactional; failures can leave earlier changes in place. These checks do not
protect against concurrent filesystem changes; run only on trusted directories.

## Permissions and access

- The generated password uses `openssl rand -base64 32` and is saved in
  `/opt/unsloth/.unsloth-pass`, service-owned with mode `600`. It is never printed.
  Read it as root when needed. Before Studio has a readable `auth/auth.db`, the
  launcher supplies it through `UNSLOTH_STUDIO_PASSWORD`, not a CLI argument.
- The installation and Studio root directories are `755`. After upstream
  verification, the installer assigns the service group to the shared venv,
  Studio's `python`, `uv`, `cache/uv`, and the default service-home uv Python
  and cache trees, adding group read/traverse permissions (`g+rX`) without
  granting group write access. Parent directories within the service home
  receive group read/traverse access too. This also repairs these permissions
  on reruns, for group members using the shared runtime with Unsloth-Desktop.
  Symlinks are not followed; custom external Python/cache locations and private
  ancestors above `UNSLOTH_DIR` need administrator permission adjustments.
  The service-home `logs` directory remains `700`, the password `600`, and
  Hugging Face credentials and Studio authentication state outside the runtime
  trees are not re-permissioned.
- Add users with `sudo usermod -aG unsloth USERNAME`, then have them log in
  again. Desktop must be configured to use the shared environment (if supported
  by that release); these permissions alone do not change its installation
  discovery or make the service-only `start-server.sh` a per-user launcher.
- Shared models are root-owned, `ai-models`-group-owned, mode `2775`. The
  service account is added to this group without changing its primary group.
  An existing group (for example, created with `groupadd -r ai-models`) is reused.
  Ordinary users can read public models; only root and model-group members can
  write.
  To permit a trusted user to download into the cache, explicitly run
  `sudo usermod -aG ai-models USERNAME`, then have them log in again. Treat these
  writers as trusted: they can modify shared model artifacts. Existing cache
  contents are not recursively re-permissioned, and downloads may need
  administrator permission adjustments for collaborative writes.
- `127.0.0.1` is **loopback-only**, not LAN access. Remote users can use an SSH
  tunnel (`ssh -L 8000:127.0.0.1:8000 user@server`). Do not expose the listener
  to the LAN or Internet without appropriate authentication, TLS and firewall
  controls. The script does not implement Studio registration or multi-user
  authorization; those depend on the installed Studio release.

## Tests

```bash
bash -n install-unsloth.sh
python3 -B -m unittest discover -s tests -v
```

The tests generate and exercise the helpers in temporary directories under
`/tmp/opencode` (create that directory first if necessary). They mock ownership
changes and the Studio/AppImage/dinit executables; they do not install packages,
modify accounts, write system service files, or validate a live dinit/GPU setup.


