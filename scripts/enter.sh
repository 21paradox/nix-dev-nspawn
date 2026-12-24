#!/usr/bin/env bash
set -euo pipefail

MACHINE_NAME="${MACHINE_NAME:-nix-dev}"
DEV_USER="${DEV_USER:-swz}"
HOME_DIR="${HOME_DIR:-/mnt/nvme1/swz}"

if ! machinectl show "${MACHINE_NAME}" >/dev/null 2>&1; then
  echo "Starting container '${MACHINE_NAME}'..."
  sudo machinectl start "${MACHINE_NAME}"
  ready=0
  for _ in $(seq 1 20); do
    state="$(machinectl show "${MACHINE_NAME}" -p State --value 2>/dev/null || true)"
    if [[ "${state}" == "running" ]]; then
      ready=1
      break
    fi
    if systemctl is-failed --quiet "systemd-nspawn@${MACHINE_NAME}.service"; then
      echo "Container '${MACHINE_NAME}' failed to start:" >&2
      systemctl status "systemd-nspawn@${MACHINE_NAME}.service" --no-pager -l >&2 || true
      exit 1
    fi
    sleep 0.5
  done
  if [[ "${ready}" -ne 1 ]]; then
    echo "Timed out waiting for container '${MACHINE_NAME}' to reach running state." >&2
    exit 1
  fi
fi

if [[ "${PWD}" == "${HOME_DIR}" || "${PWD}" == "${HOME_DIR}/"* ]]; then
  TARGET_DIR="${PWD}"
else
  TARGET_DIR="${HOME_DIR}"
fi

TARGET_Q="$(printf '%q' "${TARGET_DIR}")"

if [[ "$#" -gt 0 ]]; then
  CMD_Q="$(printf '%q ' "$@")"
  exec sudo machinectl shell "${DEV_USER}@${MACHINE_NAME}" \
    /run/current-system/sw/bin/bash -lc "cd ${TARGET_Q} && exec ${CMD_Q}"
else
  exec sudo machinectl shell "${DEV_USER}@${MACHINE_NAME}" \
    /run/current-system/sw/bin/bash -lc "cd ${TARGET_Q} && exec /run/current-system/sw/bin/bash -l"
fi
