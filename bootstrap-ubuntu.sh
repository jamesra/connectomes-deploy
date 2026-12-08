#!/usr/bin/env bash
# bootstrap-ubuntu.sh - one-time prerequisites for a Nornir/Viking Docker host on Ubuntu (24.04/26.04).
#
# Installs what stack.ps1 needs before any PowerShell can run:
#   git, curl, openssh-server, cifs-utils, ufw
#   Docker Engine + compose plugin (Docker's apt repo; falls back to Ubuntu's docker.io + docker-compose-v2)
#   PowerShell 7 (Microsoft apt repo; falls back to snap, then the GitHub tarball)
#   NVIDIA container toolkit (only with --gpu, or when nvidia-smi is present)
# and prepares /srv/docker (layout root), /srv/connectomes-deploy (this repo) and /srv/src (source
# checkouts, still needed by stacks whose images are not published yet) owned by the deploy user.
#
# Safe to re-run. It never disables SSH password login unless --harden-ssh is given AND the deploy
# user already has ~/.ssh/authorized_keys (so you cannot lock yourself out).
#
# Usage, from the account you will deploy as (it must be able to sudo):
#   curl -fsSL https://raw.githubusercontent.com/jamesra/connectomes-deploy/main/bootstrap-ubuntu.sh -o bootstrap-ubuntu.sh
#   sudo bash bootstrap-ubuntu.sh [--gpu] [--open-web] [--harden-ssh]
#
#   --user NAME     the deploy user: an EXISTING Linux account that runs stack.ps1, owns the folders
#                   above and joins the docker group. Default: the account that ran sudo. For a
#                   dedicated account, create it first (sudo adduser NAME) and pass --user NAME.
#   --gpu           install the NVIDIA container toolkit (driver must already be installed: ubuntu-drivers install)
#   --open-web      ufw allow 80/tcp and 443/tcp (the web/proxy host)
#   --harden-ssh    key-only SSH (PasswordAuthentication no, PermitRootLogin no)
#   --root DIR      layout root (default /srv/docker)
set -euo pipefail

DEPLOY_USER="${SUDO_USER:-}"
WANT_GPU=0
OPEN_WEB=0
HARDEN_SSH=0
LAYOUT_ROOT=/srv/docker
DEPLOY_ROOT=/srv/connectomes-deploy
SRC_ROOT=/srv/src
PWSH_VERSION="${PWSH_VERSION:-7.4.6}"

ORIG_ARGS="$*"
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
need_value() { [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || { echo "$1 needs a value. Usage:" >&2; usage >&2; exit 2; }; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) need_value "$@"; DEPLOY_USER="$2"; shift 2 ;;
    --gpu) WANT_GPU=1; shift ;;
    --open-web) OPEN_WEB=1; shift ;;
    --harden-ssh) HARDEN_SSH=1; shift ;;
    --root) need_value "$@"; LAYOUT_ROOT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "bootstrap-ubuntu.sh installs packages, so run it with sudo: sudo bash $0 $ORIG_ARGS" >&2
  exit 1
fi

# The deploy user: an existing account that runs stack.ps1, owns the folders and joins the docker group.
existing_accounts() { getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $1 }' | paste -sd ' ' -; }
if [[ -z "$DEPLOY_USER" ]]; then
  cat >&2 <<EOF
No deploy user. You are running as root directly, so there is no sudo account to default to.

The deploy user is the existing Linux account that will run stack.ps1. It owns $LAYOUT_ROOT,
$DEPLOY_ROOT and $SRC_ROOT and is added to the docker group. Either:
  - log in as that account and run:  sudo bash $0 [--gpu] [--open-web]
  - or name it:                      bash $0 --user <account> [--gpu] [--open-web]
Login accounts on this host: $(existing_accounts)
EOF
  exit 1
fi
if ! id "$DEPLOY_USER" >/dev/null 2>&1; then
  cat >&2 <<EOF
The deploy user '$DEPLOY_USER' does not exist on this host. --user must name an existing account.

The deploy user is the Linux account that will run stack.ps1. It owns $LAYOUT_ROOT, $DEPLOY_ROOT
and $SRC_ROOT and is added to the docker group. Either:
  - use your own login: leave out --user (it defaults to the account that ran sudo${SUDO_USER:+, '$SUDO_USER'}):
      sudo bash $0 [--gpu] [--open-web]
  - or create a dedicated account first, then rerun:
      sudo adduser $DEPLOY_USER
      sudo bash $0 --user $DEPLOY_USER [--gpu] [--open-web]
    (To deploy to this host remotely, also put your SSH public key in /home/$DEPLOY_USER/.ssh/authorized_keys.)
Login accounts on this host: $(existing_accounts)
EOF
  exit 1
fi

# shellcheck disable=SC1091
. /etc/os-release
echo "== Ubuntu $VERSION_ID ($VERSION_CODENAME); deploy user: $DEPLOY_USER"
export DEBIAN_FRONTEND=noninteractive

echo "== base packages"
apt-get update -y
apt-get install -y ca-certificates curl gnupg git openssh-server cifs-utils ufw jq

echo "== Docker Engine"
if ! command -v docker >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  if curl -fsSL "https://download.docker.com/linux/ubuntu/dists/${VERSION_CODENAME}/Release" -o /dev/null; then
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    # Docker's own instructions write docker.sources (deb822); a second docker.list for the same
    # repo makes apt warn that every target is configured multiple times.
    if [[ -e /etc/apt/sources.list.d/docker.sources ]]; then
      echo "   docker.sources already configures Docker's apt repo; not writing docker.list"
    else
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
        > /etc/apt/sources.list.d/docker.list
    fi
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    echo "   Docker's repo has no '${VERSION_CODENAME}' yet; using Ubuntu packages"
    apt-get install -y docker.io docker-compose-v2 docker-buildx || apt-get install -y docker.io docker-compose-v2
  fi
fi
systemctl enable --now docker
usermod -aG docker "$DEPLOY_USER"
docker compose version

echo "== Docker daemon defaults (log limits, address pools)"
# Merged into daemon.json; other keys (e.g. the NVIDIA runtime) are kept, and a key already set is left alone.
# - Log limits: without them the json-file logs of long-running containers grow until the disk fills. They apply to
#   containers created after the daemon restarts.
# - Address pools: networks Docker creates without a subnet come only from 172.16.0.0/12 in /24s, never 192.168.x.
#   On 2026-12-07 a network Docker gave 192.168.0.0/20 captured the LAN's SQL server and took Identity down (James,
#   q001096). Check that 172.16.0.0/12 isn't routed on the site's network (ip route) before relying on it.
# Never restart the daemon under running containers: that is an outage, left to the operator.
daemon_json=/etc/docker/daemon.json
[[ -s $daemon_json ]] || echo '{}' > "$daemon_json"
changed=0
if [[ "$(jq -r '."log-opts"."max-size" // empty' "$daemon_json")" == "" ]]; then
  jq '. + {"log-driver": (."log-driver" // "json-file"), "log-opts": ((."log-opts" // {}) + {"max-size": "50m", "max-file": "5"})}' \
    "$daemon_json" > "$daemon_json.new" && mv "$daemon_json.new" "$daemon_json"
  echo "   log limits: 50m x 5 per container"
  changed=1
else
  echo "   $daemon_json already sets log-opts.max-size; left as is"
fi
if [[ "$(jq -r '."default-address-pools" // empty' "$daemon_json")" == "" ]]; then
  jq '. + {"default-address-pools": [{"base": "172.16.0.0/12", "size": 24}]}' \
    "$daemon_json" > "$daemon_json.new" && mv "$daemon_json.new" "$daemon_json"
  echo "   address pools: 172.16.0.0/12 in /24s"
  changed=1
else
  echo "   $daemon_json already sets default-address-pools; left as is"
fi
if (( changed )); then
  if [[ -z "$(docker ps -q)" ]]; then
    systemctl restart docker
    echo "   daemon restarted"
  else
    echo "   written to $daemon_json; containers are running, so the daemon was NOT restarted."
    echo "   They take effect after 'sudo systemctl restart docker' at a quiet moment, then each stack's 'restart'."
  fi
fi

echo "== PowerShell 7"
if ! command -v pwsh >/dev/null 2>&1; then
  ok=0
  deb="/tmp/packages-microsoft-prod.deb"
  if curl -fsSL "https://packages.microsoft.com/config/ubuntu/${VERSION_ID}/packages-microsoft-prod.deb" -o "$deb"; then
    dpkg -i "$deb" && apt-get update -y && apt-get install -y powershell && ok=1 || true
  fi
  if [[ $ok -eq 0 ]] && command -v snap >/dev/null 2>&1; then
    snap install powershell --classic && ok=1 || true
  fi
  if [[ $ok -eq 0 ]]; then
    arch="x64"; [[ "$(uname -m)" == "aarch64" ]] && arch="arm64"
    tgz="/tmp/powershell-${PWSH_VERSION}.tar.gz"
    curl -fsSL "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-${arch}.tar.gz" -o "$tgz"
    mkdir -p /opt/microsoft/powershell/7
    tar -xzf "$tgz" -C /opt/microsoft/powershell/7
    chmod +x /opt/microsoft/powershell/7/pwsh
    ln -sf /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh
  fi
fi
pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'

if [[ $WANT_GPU -eq 1 ]] || command -v nvidia-smi >/dev/null 2>&1; then
  echo "== NVIDIA container toolkit"
  if ! command -v nvidia-smi >/dev/null 2>&1; then
    echo "   WARNING: no NVIDIA driver (nvidia-smi). Install it first: sudo ubuntu-drivers install && reboot" >&2
  fi
  if ! command -v nvidia-ctk >/dev/null 2>&1; then
    curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
    curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
      | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
      > /etc/apt/sources.list.d/nvidia-container-toolkit.list
    apt-get update -y
    apt-get install -y nvidia-container-toolkit
  fi
  nvidia-ctk runtime configure --runtime=docker
  systemctl restart docker
fi

echo "== layout folders"
mkdir -p "$LAYOUT_ROOT" "$DEPLOY_ROOT" "$SRC_ROOT"
chown "$DEPLOY_USER":"$DEPLOY_USER" "$LAYOUT_ROOT" "$DEPLOY_ROOT" "$SRC_ROOT"

echo "== firewall (ufw)"
ufw allow OpenSSH
if [[ $OPEN_WEB -eq 1 ]]; then ufw allow 80/tcp; ufw allow 443/tcp; fi
ufw --force enable
ufw status
echo "   NOTE: ports published by Docker bypass ufw. stack configs bind internal ports to 127.0.0.1;"
echo "   restrict cross-host ports (e.g. segmentation 40443-40447 from the web host) in the DOCKER-USER chain."

echo "== sshd"
systemctl enable --now ssh
if [[ $HARDEN_SSH -eq 1 ]]; then
  home_dir="$(getent passwd "$DEPLOY_USER" | cut -d: -f6)"
  if [[ -s "$home_dir/.ssh/authorized_keys" ]]; then
    cat > /etc/ssh/sshd_config.d/60-nornir-hardening.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
    sshd -t && systemctl reload ssh
    echo "   key-only SSH enabled"
  else
    echo "   SKIPPED --harden-ssh: $home_dir/.ssh/authorized_keys is empty (add your key first: ssh-copy-id $DEPLOY_USER@<host>)" >&2
  fi
fi

cat <<EOF

Done. Log out and back in (docker group), then as $DEPLOY_USER:
  git clone https://github.com/jamesra/connectomes-deploy.git $DEPLOY_ROOT
  # Source checkouts, until every image is published:
  git clone --recurse-submodules https://github.com/jamesra/nornir.git $SRC_ROOT/nornir     # compute host
  git clone -b dev https://github.com/jamesra/Viking.git $SRC_ROOT/Viking                  # Viking hosts (master has only LICENSE)
  git -C $SRC_ROOT/Viking submodule update --init gRPC_Protos     # only this one; the others are not needed
  git clone --recurse-submodules https://github.com/jamesra/Sam2SegmentationTrainer.git $SRC_ROOT/Sam2Trainer   # compute host (viking-segmentation)
  pwsh $DEPLOY_ROOT/Initialize-DockerHost.ps1 -Root $LAYOUT_ROOT -Role <compute|web> -NornirRepoRoot $SRC_ROOT/nornir -VikingRepoRoot $SRC_ROOT/Viking -SetUserEnv
  (web host: omit -NornirRepoRoot)
  compute host, then: sed -i 's|^SAM2TRAINER_REPO_ROOT_HOST=\$|SAM2TRAINER_REPO_ROOT_HOST=$SRC_ROOT/Sam2Trainer|' $LAYOUT_ROOT/Run/_host/host.env
  and run the Initialize-DockerHost line again (it registers viking-segmentation from that checkout)
EOF
