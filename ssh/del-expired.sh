#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - ssh/del-expired.sh — delete expired SSH accounts now.
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/ddftwb/lib.sh /root/ddftwb/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "DELETE EXPIRED SSH"
echo ""
bash /etc/ddftwb/tools/expire-accounts.sh ssh 2>/dev/null ||
    bash "$(dirname "${BASH_SOURCE[0]}")/../tools/expire-accounts.sh" ssh 2>/dev/null ||
    {
        theme_err "expire-accounts.sh not found."
        exit 1
    }
echo ""
pause
exec m-ssh
