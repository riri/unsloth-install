#!/usr/bin/env bash
# Shared Unsloth installation for Arch/Artix. Run as root.

set -Eeuo pipefail
umask 022

GREEN='' YELLOW='' RED='' RESET=''
if [[ ${TERM:-dumb} != dumb && ! ${NO_COLOR+x} ]]; then
  GREEN=$'\033[32m'
  YELLOW=$'\033[33m'
  RED=$'\033[31m'
  RESET=$'\033[0m'
fi

die() {
  if [ $# -gt 0 ]; then
    [[ -t 2 ]] || { RED=''; RESET=''; }
    echo "%{RED}[ERROR] $@${RESET}" >&2
  fi
  exit 1
}

progress() {
  [[ -t 1 ]] || { GREEN=''; RESET=''; }
  echo -e "\n${GREEN}$@${RESET}"
}

trap 'die "Command failed at line $LINENO; installation may be partially complete."' ERR

: "${UNSLOTH_DIR:=/opt/unsloth}"
: "${MODELS_DIR:=/opt/unsloth-models}"
: "${UNSLOTH_USER:=unsloth}"
: "${UNSLOTH_SHELL:=/bin/bash}"
: "${PYTHON_VERSION:=3.12}"
: "${UNSLOTH_PACKAGE:=unsloth}"
: "${TORCH_BACKEND:=auto}"
: "${SERVER_MODULE:=unsloth.studio.server}"
: "${BIND_ADDRESS:=127.0.0.1}"
: "${PORT:=8000}"
: "${WORKSPACE_RELATIVE:=.local/share/unsloth}"
: "${SYSTEM_PACKAGES:=python python-pip curl wget git base-devel libglvnd mesa libreoffice-fresh ffmpeg ghostscript openssl uv}"
: "${INSTALL_SYSTEM_PACKAGES:=1}"
: "${CONFIRM:=1}"
: "${START_SERVER:=0}"
: "${UV_BIN:=}"

usage() {
    cat <<'EOF'
Usage: sudo [VARIABLE=value ...] bash $(basename "$0") [--yes] [--start] [--help]

  --yes    Skip critical-step confirmation (also CONFIRM=0).
  --start  Start the server after installation (also START_SERVER=1).

Defaults and all configuration variables are documented in README.md.
EOF
}

for argument in "$@"; do
  case "$argument" in
  --yes) CONFIRM=0 ;;
  --start) START_SERVER=1 ;;
  --help|-h) usage; exit 0 ;;
  *) die "Unknown argument: $argument" ;;
  esac
done

confirm() {
    local answer
    [[ $CONFIRM == 1 ]] || return 0
    [[ -t 1 ]] || { YELLOW=''; RESET=''; }
    echo "${GREEN}[?]$1${RESET}" >/dev/tty || die 'No terminal; use --yes for unattended installation.'
    read -r answer </dev/tty || die 'Confirmation cancelled.'
    [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || die 'Cancelled.'
}

[[ $EUID == 0 ]] || die 'Run this script as root.'
[[ $UNSLOTH_USER =~ ^[a-z_][a-z0-9_-]*\$?$ && $UNSLOTH_USER != root ]] || die 'Invalid service username.'

for directory in "$UNSLOTH_DIR" "$MODELS_DIR"; do
  [[ $directory == /* && $directory != / && $directory != *$'\n'* ]] || die 'Installation paths must be absolute, non-root paths without newlines.'
  [[ ! -L $directory ]] || die "Refusing symlink: $directory"
done

UNSLOTH_DIR=$(realpath -m -- "$UNSLOTH_DIR")
MODELS_DIR=$(realpath -m -- "$MODELS_DIR")
[[ $UNSLOTH_DIR != / && $MODELS_DIR != / ]] || die 'Refusing a root directory.'
[[ $MODELS_DIR != "$UNSLOTH_DIR" && $MODELS_DIR != "$UNSLOTH_DIR/"* && $UNSLOTH_DIR != "$MODELS_DIR/"* ]] || die 'Installation and model directories must not overlap.'
[[ $WORKSPACE_RELATIVE != /* && $WORKSPACE_RELATIVE != *..* && -n $WORKSPACE_RELATIVE ]] || die 'Workspace must be a relative path without .. components.'
[[ $BIND_ADDRESS =~ ^[a-zA-Z0-9.:_-]+$ ]] || die 'Invalid bind address.'

[[ $PORT =~ ^[0-9]{1,5}$ ]] && (( 10#$PORT > 0 && 10#$PORT < 65536 )) || die 'Invalid port.'

for toggle in "$CONFIRM" "$START_SERVER" "$INSTALL_SYSTEM_PACKAGES"; do
  [[ $toggle == 0 || $toggle == 1 ]] || die 'Boolean variables must be 0 or 1.'
done
for command in runuser useradd getent realpath install; do
  command -v "$command" >/dev/null || die "Missing prerequisite: $command"
done

if [[ $INSTALL_SYSTEM_PACKAGES == 1 ]]; then
  command -v pacman >/dev/null || die 'pacman is required, or set INSTALL_SYSTEM_PACKAGES=0.'
  confirm 'Upgrade the system and install dependencies with pacman?'
   printf '\n==> Installing system dependencies\n'
  read -r -a packages <<< "$SYSTEM_PACKAGES"
  pacman -Syu --needed --noconfirm "${packages[@]}"
  progress 'System dependencies installed'
fi

command -v openssl >/dev/null || die 'openssl is required.'
[[ -n $UV_BIN ]] || UV_BIN=$(command -v uv) || die 'Install uv first, or set UV_BIN to its absolute path.'
[[ $UV_BIN == /* && -x $UV_BIN ]] || die 'UV_BIN must be an absolute executable path accessible to the service user.'

confirm "Create or reuse $UNSLOTH_USER and configure $UNSLOTH_DIR and $MODELS_DIR?"
if getent passwd "$UNSLOTH_USER" >/dev/null; then
  IFS=: read -r _ _ uid _ _ home _ < <(getent passwd "$UNSLOTH_USER")
  [[ $uid != 0 && $home == "$UNSLOTH_DIR" ]] || die 'Existing account must be non-root and have the configured installation directory as its home.'
else
  useradd -r -U -m -d "$UNSLOTH_DIR" -s "$UNSLOTH_SHELL" "$UNSLOTH_USER"
fi
UNSLOTH_GROUP=$(id -gn "$UNSLOTH_USER")
install -d -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 755 "$UNSLOTH_DIR"
install -d -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 700 "$UNSLOTH_DIR/logs" "$UNSLOTH_DIR/studio"
# Group-writable, setgid shared cache; ordinary users can read public models.
install -d -o root -g "$UNSLOTH_GROUP" -m 2775 "$MODELS_DIR"

as_service() {
  runuser -u "$UNSLOTH_USER" -- env HOME="$UNSLOTH_DIR" "$@"
}

as_service "$UV_BIN" --version
progress 'Service account and directories ready'

confirm "Install/update $UNSLOTH_PACKAGE in $UNSLOTH_DIR/venv and replace generated helper scripts?"
if [[ ! -e $UNSLOTH_DIR/venv ]]; then
  as_service "$UV_BIN" venv --python "$PYTHON_VERSION" "$UNSLOTH_DIR/venv"
fi
[[ -x $UNSLOTH_DIR/venv/bin/python ]] || die 'Existing venv is not a usable Python environment.'
as_service "$UV_BIN" pip install --python "$UNSLOTH_DIR/venv/bin/python" --torch-backend="$TORCH_BACKEND" "$UNSLOTH_PACKAGE"
as_service "$UNSLOTH_DIR/venv/bin/python" -c 'import unsloth; print("Unsloth import verified")'
progress 'Virtual environment installed and import verified'

PASS_FILE="$UNSLOTH_DIR/.pass"
[[ ! -L $PASS_FILE ]] || die 'Refusing a symlink password file.'
if [[ ! -e $PASS_FILE ]]; then
  (umask 077; openssl rand -base64 32 > "$PASS_FILE")
fi
[[ -s $PASS_FILE && -f $PASS_FILE ]] || die 'Password file is empty or not a regular file.'
chown "$UNSLOTH_USER:$UNSLOTH_GROUP" "$PASS_FILE"
chmod 600 "$PASS_FILE"

# printf %q safely embeds configurable values in generated Bash scripts.
for helper in start-server.sh env.sh; do
  [[ ! -e $UNSLOTH_DIR/$helper && ! -L $UNSLOTH_DIR/$helper ]] || confirm "Replace existing $UNSLOTH_DIR/$helper?"
  [[ ! -L $UNSLOTH_DIR/$helper ]] || die "Refusing symlink helper: $helper"
done

{
  printf '#!/usr/bin/env bash\nset -Eeuo pipefail\numask 077\n'
  printf 'UNSLOTH_DIR=%q\nMODELS_DIR=%q\nSERVICE_USER=%q\nSERVER_MODULE=%q\nBIND_ADDRESS=%q\nPORT=%q\n' \
    "$UNSLOTH_DIR" "$MODELS_DIR" "$UNSLOTH_USER" "$SERVER_MODULE" "$BIND_ADDRESS" "$PORT"
  cat <<'EOF'
if [[ $(id -un) != "$SERVICE_USER" ]]; then
    printf 'Run as the service account: sudo -u %s -- %s/start-server.sh\n' "$SERVICE_USER" "$UNSLOTH_DIR" >&2
    exit 1
fi
export HF_HOME="$UNSLOTH_DIR/studio/huggingface"
export HF_HUB_CACHE="$MODELS_DIR"
cd "$UNSLOTH_DIR"
password=$(< "$UNSLOTH_DIR/.pass")
exec "$UNSLOTH_DIR/venv/bin/python" -m "$SERVER_MODULE" --secure -H "$BIND_ADDRESS:$PORT" --password "$password"
EOF
} > "$UNSLOTH_DIR/start-server.sh"

{
  printf '# Source this file from Bash; no shell startup files are modified.\n'
  printf 'export UNSLOTH_DIR=%q\nexport HF_HUB_CACHE=%q\n' "$UNSLOTH_DIR" "$MODELS_DIR"
  printf 'export UNSLOTH_WORKSPACE="${UNSLOTH_WORKSPACE:-$HOME/"%q"}"\n' "$WORKSPACE_RELATIVE"
  cat <<'EOF'
export HF_HOME="$UNSLOTH_WORKSPACE/huggingface"
mkdir -p -- "$UNSLOTH_WORKSPACE" "$HF_HOME" || return 1
source "$UNSLOTH_DIR/venv/bin/activate"
unsloth-studio() { "$UNSLOTH_DIR/start-server.sh" "$@"; }
EOF
} > "$UNSLOTH_DIR/env.sh"

chown root:root "$UNSLOTH_DIR/start-server.sh" "$UNSLOTH_DIR/env.sh"
chmod 755 "$UNSLOTH_DIR/start-server.sh"
chmod 644 "$UNSLOTH_DIR/env.sh"
progress 'Password and local helpers ready (existing password preserved)'

if [[ $START_SERVER == 1 ]]; then
  confirm "Start Studio at $BIND_ADDRESS:$PORT using the guide's server command?"
  as_service "$UNSLOTH_DIR/venv/bin/python" -c 'import importlib, sys; importlib.import_module(sys.argv[1])' "$SERVER_MODULE"
  as_service bash -c 'nohup "$1/start-server.sh" > "$1/logs/server.log" 2>&1 < /dev/null & echo $! > "$1/studio/server.pid"' bash "$UNSLOTH_DIR"
  progress "Server launch requested; check $UNSLOTH_DIR/logs/server.log (not a health check)"
fi
progress 'Installation finished'
printf 'Source helpers: source %q/env.sh\nStart server: sudo -u %q -- %q/start-server.sh\nPassword: %s (mode 600; not printed)\nURL: http://%s:%s\n' \
  "$UNSLOTH_DIR" "$UNSLOTH_USER" "$UNSLOTH_DIR" "$PASS_FILE" "$BIND_ADDRESS" "$PORT"

