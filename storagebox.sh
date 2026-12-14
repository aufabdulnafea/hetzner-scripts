#!/usr/bin/env bash
# Set up and mount a Hetzner Storage Box (or one folder of it) over SSHFS.
#
# Usage:
#   ./storagebox.sh setup     [remote_dir] [mount_point]  # everything: deps, key, test, mount at boot
#   ./storagebox.sh mount     [remote_dir] [mount_point]  # mount now, until reboot
#   ./storagebox.sh umount    [mount_point]
#   ./storagebox.sh status    [mount_point]
#   ./storagebox.sh persist   [remote_dir] [mount_point]  # add /etc/fstab entry (auto-mount on access)
#   ./storagebox.sh unpersist [mount_point]               # remove that /etc/fstab entry
#   ./storagebox.sh install-key                           # upload SB_KEY.pub using SB_PASSWORD
#   ./storagebox.sh ssh                                   # shell on the box
#
# remote_dir is relative to the account's home; leave it "" for a sub-account (already jailed to its folder).
# Settings come from .env next to this script; env vars override, e.g.
#   SB_USER=u751794-sub1 ./storagebox.sh setup
set -euo pipefail

env_file="$(dirname "$0")/.env"
# shellcheck source=/dev/null
[[ -f "$env_file" ]] && source "$env_file"

SB_USER="${SB_USER:-u751794}"                      # Storage Box user or sub-account (u751794-sub1)
SB_HOST="${SB_HOST:-$SB_USER.your-storagebox.de}"
SB_PORT="${SB_PORT:-23}"                           # port 23 = Storage Box SSH (supports sshfs + mkdir)
SB_KEY="${SB_KEY:-$HOME/.ssh/id_ed25519_hetzner_storage_box}"

[[ $EUID -ne 0 ]] || { echo "Run as your normal user; the script calls sudo where needed." >&2; exit 1; }

ssh_opts=(-p "$SB_PORT" -i "$SB_KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new)
tag="# storagebox.sh"                              # marks our /etc/fstab lines

# ~/storagebox, ~/storagebox-sub1, ~/storagebox-projects ...
default_mnt() {
  local m="$HOME/storagebox"
  [[ "$SB_USER" == *-* ]] && m+="-${SB_USER#*-}"
  [[ -n "${1:-}" ]] && m+="-${1//\//-}"
  echo "$m"
}

key_works() { ssh "${ssh_opts[@]}" -o BatchMode=yes -o ConnectTimeout=10 "$SB_USER@$SB_HOST" ls >/dev/null 2>&1; }

# fstab mounts belong to root, so fall back to sudo.
unmount() { fusermount3 -u "$1" 2>/dev/null || fusermount -u "$1" 2>/dev/null || sudo umount "$1"; }

ensure_remote_dir() { [[ -z "$1" ]] || ssh "${ssh_opts[@]}" "$SB_USER@$SB_HOST" mkdir -p "$1"; }

install_deps() {
  local missing=()
  for c in sshfs sshpass; do command -v "$c" >/dev/null || missing+=("$c"); done
  [[ ${#missing[@]} -eq 0 ]] || { sudo apt-get update && sudo apt-get install -y "${missing[@]}"; }
}

install_key() {
  [[ -n "${SB_PASSWORD:-}" ]] || { echo "Set SB_PASSWORD in $env_file (password of $SB_USER)" >&2; exit 1; }
  # sshpass -e reads SSHPASS from env, so the password never shows in `ps`.
  SSHPASS="$SB_PASSWORD" sshpass -e ssh -p "$SB_PORT" -o StrictHostKeyChecking=accept-new \
    -o PubkeyAuthentication=no -o PreferredAuthentications=password \
    "$SB_USER@$SB_HOST" install-ssh-key < "$SB_KEY.pub"
}

persist() {
  local remote_dir="$1" mnt="$2"
  [[ "$mnt" != *[[:space:]]* ]] || { echo "Mount point must not contain spaces: $mnt" >&2; exit 1; }
  if grep -qF "$tag $mnt" /etc/fstab; then echo "Already in /etc/fstab: $mnt"; return; fi
  # A user-only sshfs mount (from `mount`) hides the folder from root and fails the fstab check.
  if mountpoint -q "$mnt"; then echo "Unmounting temporary mount at $mnt"; unmount "$mnt"; fi
  mkdir -p "$mnt"
  local opts="port=$SB_PORT,IdentityFile=$SB_KEY,IdentitiesOnly=yes,StrictHostKeyChecking=accept-new"
  opts+=",uid=$(id -u),gid=$(id -g),allow_other,reconnect,ServerAliveInterval=15,ServerAliveCountMax=3"
  opts+=",_netdev,nofail,x-systemd.automount,x-systemd.mount-timeout=30"
  local backup; backup="/etc/fstab.bak.$(date +%Y%m%d-%H%M%S)"
  sudo cp /etc/fstab "$backup"
  printf '%s %s\n%s@%s:%s %s fuse.sshfs %s 0 0\n' "$tag" "$mnt" "$SB_USER" "$SB_HOST" "$remote_dir" "$mnt" "$opts" \
    | sudo tee -a /etc/fstab >/dev/null
  # A broken fstab can stop boot: verify, and roll back on any error.
  local check
  if ! check="$(sudo findmnt --verify --tab-file /etc/fstab 2>&1)"; then
    sudo cp "$backup" /etc/fstab
    echo "$check" >&2
    echo "fstab check failed (see [E] lines above), restored $backup" >&2; exit 1
  fi
  sudo systemctl daemon-reload
  sudo systemctl restart remote-fs.target
  echo "Added to /etc/fstab (backup: $backup). Mounts on first access to $mnt and after every boot."
}

unpersist() {
  local mnt="$1"
  grep -qF "$tag $mnt" /etc/fstab || { echo "No storagebox.sh entry for $mnt in /etc/fstab"; return; }
  sudo umount "$mnt" 2>/dev/null || true
  local backup; backup="/etc/fstab.bak.$(date +%Y%m%d-%H%M%S)"
  sudo cp /etc/fstab "$backup"
  # Delete our marker line and the entry line right after it.
  sudo sed -i "\|^$tag $mnt\$|,+1d" /etc/fstab
  sudo systemctl daemon-reload
  echo "Removed $mnt from /etc/fstab (backup: $backup)."
}

cmd="${1:-}"
case "$cmd" in
  setup)
    remote_dir="${2:-}"; mnt="${3:-$(default_mnt "$remote_dir")}"
    echo "== 1/5 packages";  install_deps
    echo "== 2/5 ssh key"
    [[ -f "$SB_KEY" ]] || ssh-keygen -t ed25519 -N "" -C "storagebox-$SB_USER" -f "$SB_KEY"
    echo "== 3/5 key login"
    if key_works; then echo "Key already accepted."; else install_key; fi
    key_works || { echo "Key login still fails. Check 'SSH support' and 'External reachability' for $SB_USER in the Hetzner Console." >&2; exit 1; }
    echo "== 4/5 remote folder"; ensure_remote_dir "$remote_dir"
    echo "== 5/5 mount at boot"; persist "$remote_dir" "$mnt"
    ls "$mnt" >/dev/null && df -h "$mnt"
    echo "Done. You can now remove SB_PASSWORD from $env_file."
    ;;
  mount)
    remote_dir="${2:-}"; mnt="${3:-$(default_mnt "$remote_dir")}"
    command -v sshfs >/dev/null || { echo "sshfs missing: run ./storagebox.sh setup or sudo apt install sshfs" >&2; exit 1; }
    [[ -f "$SB_KEY" ]] || { echo "SSH key not found: $SB_KEY" >&2; exit 1; }
    mountpoint -q "$mnt" && { echo "Already mounted: $mnt"; exit 0; }
    mkdir -p "$mnt"
    ensure_remote_dir "$remote_dir"
    # Empty remote path = the account's home directory.
    sshfs "$SB_USER@$SB_HOST:$remote_dir" "$mnt" \
      -p "$SB_PORT" -o IdentityFile="$SB_KEY",IdentitiesOnly=yes,StrictHostKeyChecking=accept-new \
      -o reconnect,ServerAliveInterval=15,ServerAliveCountMax=3 \
      -o idmap=user,follow_symlinks
    echo "Mounted $SB_USER@$SB_HOST:${remote_dir:-~} -> $mnt"
    ;;
  umount|unmount) mnt="${2:-$(default_mnt)}"; unmount "$mnt"; echo "Unmounted $mnt" ;;
  status)
    mnt="${2:-$(default_mnt)}"
    if mountpoint -q "$mnt"; then df -h "$mnt"; else echo "Not mounted: $mnt"; fi
    if grep -qF "$tag $mnt" /etc/fstab; then echo "Mounted at boot: yes"; else echo "Mounted at boot: no"; fi
    ;;
  persist)     remote_dir="${2:-}"; persist "$remote_dir" "${3:-$(default_mnt "$remote_dir")}" ;;
  unpersist)   unpersist "${2:-$(default_mnt)}" ;;
  install-key) install_key; echo "Key installed for $SB_USER. Test with: ./storagebox.sh ssh" ;;
  ssh)         exec ssh "${ssh_opts[@]}" "$SB_USER@$SB_HOST" ;;
  *)           sed -n '2,16p' "$0"; exit 1 ;;
esac
