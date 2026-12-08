#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - check reality account (online users).
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/ddftwb/reality ]] && DIR=/etc/ddftwb/reality
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh; do [[ -f "$_t" ]] && {
    source "$_t"
    break
}; done
for _x in /etc/ddftwb/xray/xray-users.sh "$DIR/../xray/xray-users.sh"; do
    [[ -f "$_x" ]] && {
        source "$_x"
        break
    }
done
clear
theme_banner "VLESS REALITY — CHECK ACCOUNT"
echo ""
xray_check_user reality || true
echo ""
pause
exec m-reality
