#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - check ssws account.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/xray ]] && DIR=/etc/autoscriptvpn/xray
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh; do [[ -f "$_t" ]] && {
    source "$_t"
    break
}; done
source "$DIR/xray-users.sh"
clear
theme_banner "SSWS — CHECK ACCOUNT"
echo ""
xray_check_user ssws || true
echo ""
pause
exec bash "$DIR/menu-proto.sh" ssws
