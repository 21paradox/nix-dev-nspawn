#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

MACHINE_NAME="${MACHINE_NAME:-nix-dev}"
HOME_DIR="${HOME_DIR:-/mnt/nvme1/swz}"
NSPAWN_FILE="/etc/systemd/nspawn/${MACHINE_NAME}.nspawn"
TEMPLATE_FILE="${REPO_DIR}/nspawn/dev.nspawn.template"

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

mkdir -p /etc/systemd/nspawn
sed \
  -e "s|__HOST_NIX_DIR__|${HOST_NIX_DIR}|g" \
  -e "s|__HOME_DIR__|${HOME_DIR}|g" \
  "${TEMPLATE_FILE}" \
  > "${NSPAWN_FILE}"

echo "=== Written ${NSPAWN_FILE} ==="
cat "${NSPAWN_FILE}"

echo "=== Restarting systemd-nspawn@${MACHINE_NAME}.service ==="
systemctl restart "systemd-nspawn@${MACHINE_NAME}.service"
systemctl is-active "systemd-nspawn@${MACHINE_NAME}.service"
