#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - mieru/list-mieru.sh — list Mieru users.
DB="/etc/mieru/users.db"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "MIERU MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    theme_err "No Mieru users found."
    pause
    exec m-mieru
fi
printf ' %-16s %-14s %s\n' "USERNAME" "EXPIRES" "PROTOCOL"
echo " ------------------------------------------------"
while read -r u _p exp; do
    [[ -z "$u" ]] && continue
    printf ' %-16s %-14s %s\n' "$u" "$exp" "mieru"
done <"$DB"
echo ""
pause
exec m-mieru
