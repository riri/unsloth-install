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
    printf '%s[ERROR] %s%s\n' "$RED" "$*" "$RESET" >&2
  fi
  exit 1
}

progress() {
  [[ -t 1 ]] || { GREEN=''; RESET=''; }
  echo -e "\n${GREEN}$@${RESET}"
}

trap 'die "Command failed at line $LINENO; installation may be partially complete."' ERR

: "${UNSLOTH_DIR:=/opt/unsloth}"
: "${MODELS_DIR:=/opt/ai-models/hf}"
: "${MODELS_GROUP:=ai-models}"
: "${UNSLOTH_USER:=unsloth}"
: "${UNSLOTH_SHELL:=/bin/bash}"
: "${PYTHON_VERSION:=3.12}"
: "${UNSLOTH_INSTALLER_URL:=https://unsloth.ai/install.sh}"
: "${UNSLOTH_INSTALLER_FILE:=}"
: "${BIND_ADDRESS:=127.0.0.1}"
: "${PORT:=8000}"
: "${WORKSPACE_RELATIVE:=.local/share/unsloth}"
: "${SYSTEM_PACKAGES:=python python-pip curl wget git base-devel libglvnd mesa libreoffice-fresh ffmpeg ghostscript openssl uv}"
: "${INSTALL_SYSTEM_PACKAGES:=1}"
: "${CONFIRM:=1}"
: "${UV_BIN:=}"

usage() {
    cat <<'EOF'
Usage: sudo [VARIABLE=value ...] bash $(basename "$0") [--yes] [--help]

  --yes    Skip critical-step confirmation (also CONFIRM=0).

Defaults and all configuration variables are documented in README.md.
EOF
}

for argument in "$@"; do
  case "$argument" in
  --yes) CONFIRM=0 ;;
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
[[ $MODELS_GROUP =~ ^[a-z_][a-z0-9_-]*\$?$ && $MODELS_GROUP != root ]] || die 'Invalid shared models group.'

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

for toggle in "$CONFIRM" "$INSTALL_SYSTEM_PACKAGES"; do
  [[ $toggle == 0 || $toggle == 1 ]] || die 'Boolean variables must be 0 or 1.'
done
for command in runuser useradd usermod groupadd getent realpath install openssl curl dash; do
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
if ! getent group "$MODELS_GROUP" >/dev/null; then
  groupadd -r "$MODELS_GROUP"
fi
usermod -aG "$MODELS_GROUP" "$UNSLOTH_USER"
install -d -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 755 "$UNSLOTH_DIR"
install -d -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 700 "$UNSLOTH_DIR/logs"
install -d -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 755 "$UNSLOTH_DIR/studio"
# Group-writable, setgid shared cache; ordinary users can read public models.
mkdir -p -- "$(dirname "$MODELS_DIR")"
install -d -o root -g "$MODELS_GROUP" -m 2775 "$MODELS_DIR"

as_service() {
  runuser -u "$UNSLOTH_USER" -- env HOME="$UNSLOTH_DIR" "$@"
}

as_service "$UV_BIN" --version
progress 'Service account and directories ready'

for group in render video; do
  if getent group "$group" >/dev/null; then
    usermod -aG "$group" "$UNSLOTH_USER"
  fi
done

confirm "Run the official Unsloth installer as $UNSLOTH_USER in $UNSLOTH_DIR/studio and replace generated helper scripts?"
# Download as the service account into a private temporary directory. A supplied
# local copy allows administrators to review/pin upstream code before execution.
installer_tmp=$(as_service mktemp -d "$UNSLOTH_DIR/.installer.XXXXXXXX")
trap 'as_service rm -f -- "$installer_tmp/install.sh"; as_service rmdir -- "$installer_tmp"' EXIT
if [[ -n $UNSLOTH_INSTALLER_FILE ]]; then
  [[ -f $UNSLOTH_INSTALLER_FILE && -r $UNSLOTH_INSTALLER_FILE ]] || die 'Installer file must be a readable regular file.'
  install -o "$UNSLOTH_USER" -g "$UNSLOTH_GROUP" -m 600 -- "$UNSLOTH_INSTALLER_FILE" "$installer_tmp/install.sh"
else
  [[ $UNSLOTH_INSTALLER_URL == https://* ]] || die 'Installer URL must use HTTPS.'
  as_service curl --fail --show-error --location --proto '=https' --proto-redir '=https' \
    "$UNSLOTH_INSTALLER_URL" -o "$installer_tmp/install.sh"
fi
as_service env PATH="$(dirname -- "$UV_BIN"):$PATH" UNSLOTH_STUDIO_HOME="$UNSLOTH_DIR/studio" \
  UNSLOTH_PYTHON="$PYTHON_VERSION" HF_HOME="$UNSLOTH_DIR/studio/huggingface" \
  HF_HUB_CACHE="$MODELS_DIR" UNSLOTH_SKIP_AUTOSTART=1 \
  UNSLOTH_INSTALL_SYSTEMD=0 UNSLOTH_INSTALL_LAUNCHD=0 UV_NO_MODIFY_PATH=1 \
  sh "$installer_tmp/install.sh" --skip-autostart --python "$PYTHON_VERSION" </dev/null
VENV_DIR="$UNSLOTH_DIR/studio/unsloth_studio"
[[ -x $VENV_DIR/bin/unsloth ]] || die 'Official installer did not create the expected Studio CLI.'
as_service env UNSLOTH_STUDIO_HOME="$UNSLOTH_DIR/studio" "$VENV_DIR/bin/unsloth" studio verify-install
progress 'Official Studio installation verified (GPU readiness is separate)'

# Upstream and uv may create private directories despite our umask. Share only
# runtime trees, never the entire service home (credentials and logs live there).
# Do not follow symlinks: external targets need administrator review.
share_runtime() {
  local tree=$1 parent
  [[ -e $tree ]] || return 0
  [[ ! -L $tree ]] || die "Refusing symlink runtime directory: $tree"
  find "$tree" -type d -exec chgrp "$UNSLOTH_GROUP" -- {} + -exec chmod g+rx -- {} +
  find "$tree" -type f -exec chgrp "$UNSLOTH_GROUP" -- {} + -exec chmod g+rX -- {} +
  parent=$(dirname -- "$tree")
  while [[ $parent == "$UNSLOTH_DIR" || $parent == "$UNSLOTH_DIR/"* ]]; do
    [[ ! -L $parent ]] || die "Refusing symlink runtime parent: $parent"
    chgrp "$UNSLOTH_GROUP" -- "$parent"
    chmod g+rx -- "$parent"
    parent=$(dirname -- "$parent")
  done
}

for runtime in "$VENV_DIR" "$UNSLOTH_DIR/studio/python" \
  "$UNSLOTH_DIR/studio/uv" "$UNSLOTH_DIR/studio/cache/uv" \
  "$UNSLOTH_DIR/.local/share/uv/python" "$UNSLOTH_DIR/.cache/uv"; do
  share_runtime "$runtime"
done
progress "Shared runtime readable/executable by group $UNSLOTH_GROUP"

PASS_FILE="$UNSLOTH_DIR/.unsloth-pass"
[[ ! -L $PASS_FILE ]] || die 'Refusing a symlink password file.'
if [[ ! -e $PASS_FILE ]]; then
  (umask 077; openssl rand -base64 32 > "$PASS_FILE")
fi
[[ -s $PASS_FILE && -f $PASS_FILE ]] || die 'Password file is empty or not a regular file.'
chown "$UNSLOTH_USER:$UNSLOTH_GROUP" "$PASS_FILE"
chmod 600 "$PASS_FILE"

# Check every generated file before redirecting into it.
prepare_output() {
  local output=$1
  [[ ! -L $output ]] || die "Refusing symlink output: $output"
  [[ ! -e $output || -f $output ]] || die "Output is not a regular file: $output"
  [[ ! -e $output ]] || confirm "Replace existing $output?"
}

for helper in start-server.sh unsloth-studio-dinit; do
  prepare_output "$UNSLOTH_DIR/$helper"
done

{
  cat <<'EOF'
#!/usr/bin/env dash
set -eu
service_name='unsloth-studio'
started() { dinitctl is-started "$service_name" >/dev/null; }
start() { if ! started; then dinitctl start "$service_name"; fi; }
stop() { if started; then dinitctl stop "$service_name"; fi; }

case "${1:-}" in
stop) stop ;;
start) start ;;
restart) stop; start ;;
*) printf 'Usage: %s {start|stop|restart}\n' "$0" >&2; exit 1 ;;
esac
EOF
} > "$UNSLOTH_DIR/unsloth-studio-dinit"

{
  cat <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

EOF
  # printf %q safely embeds configurable values in generated Bash scripts.
  printf 'export UNSLOTH_DIR=%q\nexport UNSLOTH_SERVICE_USER=%q\n' "$UNSLOTH_DIR" "$UNSLOTH_USER"
  printf 'DEFAULT_BIND_ADDRESS=%q\nDEFAULT_PORT=%q\n' "$BIND_ADDRESS" "$PORT"
  printf 'export HF_HUB_CACHE=%q\n' "$MODELS_DIR"
  cat <<'EOF'
: "${BIND_ADDRESS:=$DEFAULT_BIND_ADDRESS}"
: "${PORT:=$DEFAULT_PORT}"
export UNSLOTH_STUDIO_HOME="$UNSLOTH_DIR/studio"
export HF_HOME="$UNSLOTH_STUDIO_HOME/huggingface"

if [[ $(id -un) != "$UNSLOTH_SERVICE_USER" ]]; then
    printf 'Run as the service account: sudo -u %s -- %s/start-server.sh\n' "$UNSLOTH_SERVICE_USER" "$UNSLOTH_DIR" >&2
    exit 1
fi

# A service-owned token file is optional; otherwise preserve an inherited token.
if [[ -r $UNSLOTH_DIR/.hf_token ]]; then
  export HF_TOKEN="$(< "$UNSLOTH_DIR/.hf_token")"
fi
if [[ ! -r $UNSLOTH_STUDIO_HOME/auth/auth.db ]]; then
  export UNSLOTH_STUDIO_PASSWORD="$(< "$UNSLOTH_DIR/.unsloth-pass")"
fi

source "$UNSLOTH_STUDIO_HOME/unsloth_studio/bin/activate"
cd "$UNSLOTH_DIR"
exec "$UNSLOTH_DIR/studio/unsloth_studio/bin/unsloth" studio \
  -H "$BIND_ADDRESS" \
  -p "$PORT" \
  --no-cloudflare \
  "$@"
EOF
} > "$UNSLOTH_DIR/start-server.sh"

chown root:root "$UNSLOTH_DIR/start-server.sh" "$UNSLOTH_DIR/unsloth-studio-dinit"
chmod 755 "$UNSLOTH_DIR/start-server.sh" "$UNSLOTH_DIR/unsloth-studio-dinit"
bash -n "$UNSLOTH_DIR/start-server.sh"
dash -n "$UNSLOTH_DIR/unsloth-studio-dinit"
progress 'Password and local helpers ready (existing password preserved)'

# create the dinit service
if ! [ -d /etc/dinit.d ]; then
  echo "dinit configuration not at the usual place /etc/dinit.d, is it a dinit system at least?" >&2
else
  prepare_output /etc/dinit.d/unsloth-studio
  [[ ! -L /var/log/dinit ]] || die 'Refusing symlink log directory: /var/log/dinit'
  install -d -o root -g root -m 755 /var/log/dinit
  [[ ! -L /var/log/dinit/unsloth-studio ]] || die 'Refusing symlink dinit log file.'
  # Dinit command arguments use double quotes, not Bash's printf %q syntax.
  dinit_launcher=${UNSLOTH_DIR//\\/\\\\}
  dinit_launcher=${dinit_launcher//\"/\\\"}
  cat > /etc/dinit.d/unsloth-studio <<EOF
type       = process
run-as     = $UNSLOTH_USER
command    = /bin/bash "$dinit_launcher/start-server.sh"
logfile    = /var/log/dinit/unsloth-studio
depends-on = network.target
EOF
  chown root:root /etc/dinit.d/unsloth-studio
  chmod 644 /etc/dinit.d/unsloth-studio
fi

# create the Desktop app helper if available
if DESKTOP_APP=$(command -v Unsloth-Desktop-Linux.AppImage); then
  DA_DIR=$(dirname "$DESKTOP_APP")
  prepare_output "$DA_DIR/unsloth-desktop"
  echo "create unsloth-desktop help in $DA_DIR"
  {
    cat <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

EOF
    printf 'UNSLOTH_APPIMAGE=%q\nexport HF_HUB_CACHE=%q\nWORKSPACE_RELATIVE=%q\n' \
      "$DESKTOP_APP" "$MODELS_DIR" "$WORKSPACE_RELATIVE"
    cat <<'EOF'
export UNSLOTH_WORKSPACE="${UNSLOTH_WORKSPACE:-$HOME/$WORKSPACE_RELATIVE}"
export HF_HOME="$UNSLOTH_WORKSPACE/huggingface"
mkdir -p -- "$UNSLOTH_WORKSPACE" "$HF_HOME" || exit 1
exec "$UNSLOTH_APPIMAGE" "$@"
EOF
  } > "$DA_DIR/unsloth-desktop"
  chown root:root "$DA_DIR/unsloth-desktop"
  chmod 755 "$DA_DIR/unsloth-desktop"
  bash -n "$DA_DIR/unsloth-desktop"
fi

progress 'Installation finished'

