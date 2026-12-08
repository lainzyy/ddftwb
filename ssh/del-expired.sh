#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/del-expired.sh — delete expired SSH accounts now.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "DELETE EXPIRED SSH"
echo ""
bash /etc/autoscriptvpn/tools/expire-accounts.sh ssh 2>/dev/null ||
    bash "$(dirname "${BASH_SOURCE[0]}")/../tools/expire-accounts.sh" ssh 2>/dev/null ||
    {
        theme_err "expire-accounts.sh not found."
        exit 1
    }
echo ""
pause
exec m-ssh
