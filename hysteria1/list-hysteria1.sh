#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - hysteria1/list-hysteria1.sh — list Hysteria1 users.
DB="/etc/hysteria1/users.db"
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/ddftwb/lib.sh /root/ddftwb/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "HYSTERIA1 MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    theme_err "No Hysteria1 users found."
    pause
    exec m-hysteria1
fi
printf ' %-16s %-14s %s\n' "USERNAME" "EXPIRES" "PROTOCOL"
echo " ------------------------------------------------"
while read -r u _p exp; do
    [[ -z "$u" ]] && continue
    printf ' %-16s %-14s %s\n' "$u" "$exp" "hysteria1"
done <"$DB"
echo ""
pause
exec m-hysteria1
