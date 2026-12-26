#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 [--dry-run] [--remove-firmware]
  --dry-run          Show what would change without invoking sudo
  --remove-firmware  Also remove the two firmware files if their hashes match
  -h, --help         Show this help
EOF
}

dry_run=no
firmware=no
for arg in "$@"; do
  case $arg in
    --dry-run) dry_run=yes ;;
    --remove-firmware) firmware=yes ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
if (( EUID == 0 )); then
  echo 'Run as your normal user, without sudo.' >&2
  exit 1
fi

run() {
  if [[ $dry_run == yes ]]; then
    printf 'Would run sudo'
    printf ' %q' "$@"
    printf '\n'
  else
    sudo "$@"
  fi
}

remove_firmware() {
  local file=/lib/firmware/$1 hash=$2
  [[ -e $file || -L $file ]] || return 0
  if [[ -f $file && ! -L $file ]] && printf '%s  %s\n' "$hash" "$file" | sha256sum --check --status; then
    run rm -- "$file"
  else
    echo "Warning: leaving modified, linked or unreadable firmware in place: $file" >&2
  fi
}

if [[ -d /sys/module/pvrsrvkm ]]; then
  echo 'Leaving pvrsrvkm loaded. Unloading with active clients can hang the GPU.'
  echo 'Reboot after uninstalling to unload the module cleanly.'
fi
unit=/etc/systemd/system/gpu-late.service
if [[ -e $unit || -L $unit ]]; then
  run systemctl disable gpu-late.service
  run rm -f -- "$unit"
  run systemctl daemon-reload
fi
if [[ -e /opt/pvrsrvkm.ko || -L /opt/pvrsrvkm.ko ]]; then
  run rm -- /opt/pvrsrvkm.ko
fi
if [[ -e /opt/powervr || -L /opt/powervr ]]; then
  run rm -rf --one-file-system -- /opt/powervr
fi
if [[ $firmware == yes ]]; then
  remove_firmware rgx.fw.36.56.104.183 43eb5d054ee98bc975274198d2ed440e2f0f50b7ffcd0996a4022949f2c7909f
  remove_firmware rgx.sh.36.56.104.183 71e1b1da9b4c6b42468e378e8b835306920568088bc6669879db4a108a7747c9
fi
