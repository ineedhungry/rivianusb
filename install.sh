#!/bin/bash
#
# rivianusb bootstrap installer.
#
# Run on a freshly-imaged Raspberry Pi OS / Armbian / Debian system that you want
# to turn into a rivianusb device. Intended to be run as a curl one-liner:
#
#   curl -fsSL https://raw.githubusercontent.com/ineedhungry/rivianusb/main/install.sh | sudo bash
#
# What it does:
#   * makes sure curl is available
#   * points the existing generic installer at this repo and runs it
#
# After it finishes: edit /boot/rivianusb_setup_variables.conf (or
# /root/rivianusb_setup_variables.conf) with your Wifi + archive settings, then
# run  sudo /root/bin/setup-rivianusb  to complete setup.

set -euo pipefail

# ---- configuration (override via env if you forked/renamed/moved the repo) ----
REPO_OWNER="${REPO_OWNER:-ineedhungry}"
REPO_NAME="${REPO_NAME:-rivianusb}"
BRANCH="${BRANCH:-main}"

RAWBASE="${RAWBASE:-https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${BRANCH}}"
SOURCE_URL="${SOURCE_URL:-https://github.com/${REPO_OWNER}/${REPO_NAME}/archive/${BRANCH}.tar.gz}"

log() { echo "rivianusb-install: $*"; }

# ---- must be root ------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  echo "STOP: run this as root, e.g. pipe it to 'sudo bash' or run 'sudo -i' first." >&2
  exit 1
fi

# ---- ensure required packages ------------------------------------------------
# curl: used throughout setup. cifs-utils: provides mount.cifs for CIFS/SMB
# archiving. smbclient: handy for diagnosing SMB shares.
need_pkgs=()
command -v curl        >/dev/null 2>&1 || need_pkgs+=(curl)
command -v mount.cifs  >/dev/null 2>&1 || need_pkgs+=(cifs-utils)
command -v smbclient   >/dev/null 2>&1 || need_pkgs+=(smbclient)
if [ "${#need_pkgs[@]}" -gt 0 ]; then
  log "installing packages: ${need_pkgs[*]}"
  apt-get update -y && apt-get install -y "${need_pkgs[@]}"
fi

# ---- hand off to the generic installer, pointed at this fork ------------------
# The generic installer and the on-device scripts read RAWBASE / SOURCE_URL.
export REPO_OWNER REPO_NAME BRANCH RAWBASE SOURCE_URL
# REPO/BRANCH are also consumed by some downstream scripts
export REPO="${REPO_OWNER}"

# If recordings will live on a separate drive (DATA_DRIVE, e.g. an NVMe/SSD), or
# you otherwise don't want the installer to shrink the boot drive's root
# filesystem, skip the (fragile, reboot-driven) root-shrink step. Triggered by
# setting DATA_DRIVE or SKIP_ROOT_SHRINK=1.
GENERIC_ARGS=()
if [ -n "${DATA_DRIVE:-}" ] || [ "${SKIP_ROOT_SHRINK:-}" = "1" ]; then
  log "skipping root-filesystem shrink (recordings on a separate drive / SKIP_ROOT_SHRINK set)"
  GENERIC_ARGS+=(norootshrink)
  # Recover cleanly from a previously interrupted shrink attempt: clear the
  # marker and disarm any pending initramfs-based root shrink so the next boot
  # doesn't unexpectedly resize the root filesystem.
  if [ -e /root/RESIZE_ATTEMPTED ]; then
    log "clearing stale /root/RESIZE_ATTEMPTED and disarming any pending root shrink"
    rm -f /root/RESIZE_ATTEMPTED
    rm -f /etc/initramfs-tools/hooks/resize2fs /etc/initramfs-tools/scripts/init-premount/resize 2>/dev/null || true
    if command -v update-initramfs >/dev/null 2>&1; then
      update-initramfs -u >/dev/null 2>&1 || true
    fi
  fi
fi

log "fetching and running the setup bootstrap from ${RAWBASE}"
curl -fsSL "${RAWBASE}/setup/generic/install.sh" | bash -s -- "${GENERIC_ARGS[@]}"

log "done. Next steps:"
log "  1. Edit your config:   sudo nano /rivianusb/rivianusb_setup_variables.conf"
log "     (/rivianusb is your boot partition) - set Wifi, archive target,"
log "     CAM_SIZE (>=128G), and optionally DATA_DRIVE for an NVMe/SSD."
log "  2. Complete setup:     sudo /etc/rc.local     (or just reboot)"
log "     This fetches and runs setup-rivianusb for you."
