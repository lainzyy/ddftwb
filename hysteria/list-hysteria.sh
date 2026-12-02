#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - hysteria/list-hysteria.sh — list Hysteria2 users.
DB="/etc/hysteria/users.db"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "HYSTERIA2 MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    theme_err "No Hysteria2 users found."
    pause
    exec m-hysteria
fi
printf ' %-16s %-14s %s\n' "USERNAME" "EXPIRES" "PROTOCOL"
echo " ------------------------------------------------"
while read -r u _p exp; do
    [[ -z "$u" ]] && continue
    printf ' %-16s %-14s %s\n' "$u" "$exp" "hysteria2"
done < "$DB"
echo ""
pause
exec m-hysteria
