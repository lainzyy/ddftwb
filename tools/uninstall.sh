#!/bin/bash
# 2026//ddftwb
# ddftwb - tools/uninstall.sh — wrapper: runs the installed
# uninstaller (/etc/ddftwb/uninstall.sh) or the repo copy.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f /etc/ddftwb/uninstall.sh ]]; then
    exec bash /etc/ddftwb/uninstall.sh "$@"
elif [[ -f "$DIR/../uninstall.sh" ]]; then
    exec bash "$DIR/../uninstall.sh" "$@"
else
    echo "Uninstaller not found."
    exit 1
fi
