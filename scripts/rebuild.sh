#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
MACHINE_NAME="${MACHINE_NAME:-nix-dev}"

in_container=0
if [[ "$(hostname 2>/dev/null || true)" == "${MACHINE_NAME}" ]]; then
  in_container=1
elif [[ "$(systemd-detect-virt -c 2>/dev/null || true)" == "systemd-nspawn" ]]; then
  in_container=1
fi

if [[ "${in_container}" -eq 1 ]]; then
  exec sudo nixos-rebuild switch --flake "path:${REPO_DIR}#dev" "$@"
else
  EXTRA_Q=""
  if [[ "$#" -gt 0 ]]; then
    EXTRA_Q="$(printf ' %q' "$@")"
  fi
  REPO_Q="$(printf '%q' "path:${REPO_DIR}#dev")"
  exec sudo machinectl shell "root@${MACHINE_NAME}" \
    /run/current-system/sw/bin/bash -lc "exec nixos-rebuild switch --flake ${REPO_Q}${EXTRA_Q}"
fi
