#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

MACHINE_NAME="${MACHINE_NAME:-nix-dev}"
HOME_DIR="${HOME_DIR:-/mnt/nvme1/swz}"
NSPAWN_FILE="/etc/systemd/nspawn/${MACHINE_NAME}.nspawn"
TEMPLATE_FILE="${REPO_DIR}/nspawn/dev.nspawn.template"

NO_RESTART=0
for arg in "$@"; do
  case "$arg" in
    --no-restart)
      NO_RESTART=1
      ;;
    -h|--help)
      echo "Usage: sudo $0 [--no-restart]"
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

if [[ -z "${HOST_NIX_DIR:-}" ]]; then
  if [[ -f "${NSPAWN_FILE}" ]]; then
    detected="$(sed -nE 's|^Bind=([^:]+):/nix$|\1|p' "${NSPAWN_FILE}" | head -n 1 || true)"
    if [[ -n "${detected}" ]]; then
      HOST_NIX_DIR="${detected}"
    fi
  fi
fi
HOST_NIX_DIR="${HOST_NIX_DIR:-/mnt/nvme1/nix/nix}"

DRI_BIND="# /dev/dri not present on host"
if [[ -d /dev/dri ]]; then
  DRI_BIND="Bind=/dev/dri"
fi

mkdir -p /etc/systemd/nspawn
sed \
  -e "s|__HOST_NIX_DIR__|${HOST_NIX_DIR}|g" \
  -e "s|__HOME_DIR__|${HOME_DIR}|g" \
  -e "s|__OPTIONAL_DEVICE_BINDS__|${DRI_BIND}|g" \
  "${TEMPLATE_FILE}" \
  > "${NSPAWN_FILE}"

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

echo "=== Written ${NSPAWN_FILE} ==="
cat "${NSPAWN_FILE}"
echo "=== Written ${DROPIN_DIR}/devices.conf ==="
cat "${DROPIN_DIR}/devices.conf"

echo "=== Reloading systemd daemon ==="
systemctl daemon-reload
if [[ "${NO_RESTART}" -eq 1 ]]; then
  echo "Skipping restart (--no-restart)."
else
  echo "=== Restarting systemd-nspawn@${MACHINE_NAME}.service ==="
  systemctl restart "systemd-nspawn@${MACHINE_NAME}.service"
  systemctl is-active "systemd-nspawn@${MACHINE_NAME}.service"
fi
