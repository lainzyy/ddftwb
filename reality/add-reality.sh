#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - add reality account (VLESS Reality, TCP 8443).
# A Reality user is a VLESS user: the same UUID works on every
# VLESS inbound (WS, gRPC, mKCP, XHTTP-H3 and Reality). The
# account display shows the Reality link.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/reality ]] && DIR=/etc/autoscriptvpn/reality
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh; do [[ -f "$_t" ]] && { source "$_t"; break; }; done
for _x in /etc/autoscriptvpn/xray/xray-users.sh "$DIR/../xray/xray-users.sh"; do
    [[ -f "$_x" ]] && { source "$_x"; break; }
done
clear
theme_banner "VLESS REALITY — ADD ACCOUNT"
echo ""
xray_add_user reality || true
echo ""
pause
exec m-reality
