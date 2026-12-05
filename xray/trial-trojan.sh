#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - trial trojan account.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/xray ]] && DIR=/etc/autoscriptvpn/xray
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh; do [[ -f "$_t" ]] && { source "$_t"; break; }; done
source "$DIR/xray-users.sh"
clear
theme_banner "TROJAN — TRIAL ACCOUNT"
echo ""
xray_trial_user trojan || true
echo ""
pause
exec bash "$DIR/menu-proto.sh" trojan
