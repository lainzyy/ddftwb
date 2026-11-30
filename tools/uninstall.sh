#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/uninstall.sh — wrapper: runs the installed
# uninstaller (/etc/autoscriptvpn/uninstall.sh) or the repo copy.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f /etc/autoscriptvpn/uninstall.sh ]]; then
    exec bash /etc/autoscriptvpn/uninstall.sh "$@"
elif [[ -f "$DIR/../uninstall.sh" ]]; then
    exec bash "$DIR/../uninstall.sh" "$@"
else
    echo "Uninstaller not found."
    exit 1
fi
