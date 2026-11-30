#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/speedtest.sh — VPS speed test.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

clear
theme_banner "SPEEDTEST VPS"
echo ""
if ! command -v speedtest &>/dev/null; then
    echo "speedtest-cli is not installed — installing..."
    apt-get update -y >/dev/null 2>&1
    apt-get install -y speedtest-cli >/dev/null 2>&1 || true
fi
if ! command -v speedtest &>/dev/null; then
    theme_err "speedtest-cli could not be installed."
    pause
    exec menu
fi
echo "Testing connection... please wait..."
speedtest --simple
echo ""
theme_ok "Done."
pause
exec menu
