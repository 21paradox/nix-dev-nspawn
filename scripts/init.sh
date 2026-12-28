#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

MACHINE_NAME="${MACHINE_NAME:-nix-dev}"
MACHINE_ROOT="${MACHINE_ROOT:-/mnt/nvme1/machines/${MACHINE_NAME}}"
HOST_NIX_DIR="${HOST_NIX_DIR:-/mnt/nvme1/nix/nix}"
HOME_DIR="${HOME_DIR:-/mnt/nvme1/swz}"
NIXPKGS_SRC="/nix/store/dcvzpp2i4swicbnvdcdy9b1f8za82h2c-nixos-25.05pre-git"

ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    -y|--yes)
      ASSUME_YES=1
      ;;
    -h|--help)
      cat <<EOF
Usage: sudo $0 [-y|--yes]

Environment overrides:
  MACHINE_NAME   (default: nix-dev)
  MACHINE_ROOT   (default: /mnt/nvme1/machines/\${MACHINE_NAME})
  HOST_NIX_DIR   (default: /mnt/nvme1/nix/nix)
  HOME_DIR       (default: /mnt/nvme1/swz)

Example (create a brand-new store without modifying /mnt/nvme1/nix/nix):
  HOST_NIX_DIR=/mnt/nvme1/dev-nix sudo -E $0
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  echo "Please run with sudo: sudo $0" >&2
  exit 1
fi

if machinectl show "${MACHINE_NAME}" >/dev/null 2>&1; then
  echo "Container '${MACHINE_NAME}' is currently running. Stop it first:" >&2
  echo "  sudo machinectl stop ${MACHINE_NAME}" >&2
  exit 1
fi

cat <<EOF
=== Initializing systemd-nspawn NixOS dev container ===
  REPO_DIR:     ${REPO_DIR}
  MACHINE_NAME: ${MACHINE_NAME}
  MACHINE_ROOT: ${MACHINE_ROOT}
  HOST_NIX_DIR: ${HOST_NIX_DIR} (bound to /nix inside container)
  HOME_DIR:     ${HOME_DIR} (bound to ${HOME_DIR} and /home/swz inside container)
EOF

if [[ -d "${HOST_NIX_DIR}/store" ]]; then
  store_owner="$(stat -c '%u' "${HOST_NIX_DIR}/store")"
  if [[ "${store_owner}" -ne 0 ]]; then
    cat <<EOF

[WARNING] ${HOST_NIX_DIR}/store is currently owned by UID ${store_owner} (not root).
This script will run:
  chown 0:30000 "${HOST_NIX_DIR}/store"
  chmod 1775 "${HOST_NIX_DIR}/store"
  chown -R 0:0 "${HOST_NIX_DIR}/var/nix"
so that the container's nix-daemon can manage it.
After this, host non-root 'nix --store /mnt/nvme1/nix' will no longer be able to write to it.

To keep /mnt/nvme1/nix/nix untouched and start fresh, cancel and run:
  HOST_NIX_DIR=/mnt/nvme1/dev-nix sudo -E $0
EOF
    if [[ "${ASSUME_YES}" -ne 1 ]]; then
      read -r -p "Continue and adjust ownership? [y/N] " reply
      if [[ ! "${reply}" =~ ^[Yy]$ ]]; then
        echo "Aborted."
        exit 1
      fi
    fi
  fi
fi

mkdir -p \
  "${MACHINE_ROOT}/nix" \
  "${HOST_NIX_DIR}/store" \
  "${HOST_NIX_DIR}/var/nix/db" \
  "${HOST_NIX_DIR}/var/nix/gcroots" \
  "${HOST_NIX_DIR}/var/nix/profiles" \
  "${HOST_NIX_DIR}/var/nix/temproots"

chown 0:30000 "${HOST_NIX_DIR}/store"
chmod 1775 "${HOST_NIX_DIR}/store"
chown -R 0:0 "${HOST_NIX_DIR}/var/nix"

cleanup() {
  if mountpoint -q "${MACHINE_ROOT}/nix"; then
    umount "${MACHINE_ROOT}/nix" || true
  fi
}
trap cleanup EXIT

mount --bind "${HOST_NIX_DIR}" "${MACHINE_ROOT}/nix"

# Deliberately omit --no-bootloader so our custom installBootLoader creates /sbin/init and /etc/os-release.
nixos-install \
  --root "${MACHINE_ROOT}" \
  --flake "${REPO_DIR}#dev" \
  --no-root-passwd \
  --no-channel-copy

# Belt-and-suspenders check for systemd-nspawn --boot requirements.
if [[ ! -e "${MACHINE_ROOT}/sbin/init" ]]; then
  mkdir -p "${MACHINE_ROOT}/sbin"
  ln -sfn /nix/var/nix/profiles/system/init "${MACHINE_ROOT}/sbin/init"
fi
if [[ ! -e "${MACHINE_ROOT}/etc/os-release" ]]; then
  mkdir -p "${MACHINE_ROOT}/etc"
  ln -sfn /nix/var/nix/profiles/system/etc/os-release "${MACHINE_ROOT}/etc/os-release"
fi
# systemd-nspawn checks os-release before bind-mounting /nix, so ensure a regular file copy exists.
if [[ ! -f "${MACHINE_ROOT}/usr/lib/os-release" || -L "${MACHINE_ROOT}/usr/lib/os-release" ]]; then
  os_release_src=""
  if [[ -f "${MACHINE_ROOT}/nix/var/nix/profiles/system/etc/os-release" ]]; then
    os_release_src="${MACHINE_ROOT}/nix/var/nix/profiles/system/etc/os-release"
  elif [[ -f "${MACHINE_ROOT}/etc/os-release" ]]; then
    os_release_src="${MACHINE_ROOT}/etc/os-release"
  fi
  if [[ -n "${os_release_src}" ]]; then
    mkdir -p "${MACHINE_ROOT}/usr/lib"
    rm -f "${MACHINE_ROOT}/usr/lib/os-release"
    cp -L "${os_release_src}" "${MACHINE_ROOT}/usr/lib/os-release"
    chmod 0644 "${MACHINE_ROOT}/usr/lib/os-release"
  fi
fi

# Copy host nixpkgs snapshot into container store so nixos-rebuild works offline inside the container.
if [[ -e "${NIXPKGS_SRC}" ]]; then
  echo "Copying host nixpkgs source into container store..."
  nix copy --no-check-sigs --to "${MACHINE_ROOT}" "${NIXPKGS_SRC}"
  ln -sfn "${NIXPKGS_SRC}" "${MACHINE_ROOT}/nix/var/nix/gcroots/nixpkgs-source"
fi

umount "${MACHINE_ROOT}/nix"
trap - EXIT

mkdir -p /var/lib/machines /etc/systemd/nspawn
ln -sfn "${MACHINE_ROOT}" "/var/lib/machines/${MACHINE_NAME}"

DRI_BIND="# /dev/dri not present on host"
if [[ -d /dev/dri ]]; then
  DRI_BIND="Bind=/dev/dri"
fi

sed \
  -e "s|__HOST_NIX_DIR__|${HOST_NIX_DIR}|g" \
  -e "s|__HOME_DIR__|${HOME_DIR}|g" \
  -e "s|__OPTIONAL_DEVICE_BINDS__|${DRI_BIND}|g" \
  "${REPO_DIR}/nspawn/dev.nspawn.template" \
  > "/etc/systemd/nspawn/${MACHINE_NAME}.nspawn"

# Host systemd-nspawn@.service uses DevicePolicy=closed, so allow /dev/kvm and DRM devices explicitly.
# On NixOS, /etc/systemd/system is a read-only symlink into /nix/store, so write runtime drop-ins to /run/systemd/system.
if [[ -L /etc/systemd/system || ! -w /etc/systemd/system ]]; then
  DROPIN_BASE="/run/systemd/system"
else
  DROPIN_BASE="/etc/systemd/system"
fi
DROPIN_DIR="${DROPIN_BASE}/systemd-nspawn@${MACHINE_NAME}.service.d"
mkdir -p "${DROPIN_DIR}"
cat > "${DROPIN_DIR}/devices.conf" <<EOF
[Service]
DeviceAllow=/dev/kvm rw
DeviceAllow=char-drm rw
EOF
systemctl daemon-reload

cat <<EOF

=== Initialization complete ===
Next steps:
  1. Start container:   sudo machinectl start ${MACHINE_NAME}
  2. Enter dev shell:   ${REPO_DIR}/scripts/enter.sh
  3. Rebuild later:     ${REPO_DIR}/scripts/rebuild.sh
  4. Optional autostart: sudo systemctl enable systemd-nspawn@${MACHINE_NAME}
EOF
