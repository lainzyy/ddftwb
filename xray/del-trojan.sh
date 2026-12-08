#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - del trojan account.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/ddftwb/xray ]] && DIR=/etc/ddftwb/xray
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh; do [[ -f "$_t" ]] && {
    source "$_t"
    break
}; done
source "$DIR/xray-users.sh"
clear
theme_banner "TROJAN — DEL ACCOUNT"
echo ""
xray_del_user trojan || true
echo ""
pause
exec bash "$DIR/menu-proto.sh" trojan
