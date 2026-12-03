#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tuic/list-tuic.sh — list TUIC users.
DB="/etc/sing-box/tuic-users.db"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "TUIC MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    theme_err "No TUIC users found."
    pause
    exec m-tuic
fi
printf ' %-16s %-14s %s\n' "USERNAME" "EXPIRES" "PROTOCOL"
echo " ------------------------------------------------"
while read -r u _uuid _p exp; do
    [[ -z "$u" ]] && continue
    printf ' %-16s %-14s %s\n' "$u" "$exp" "tuic"
done < "$DB"
echo ""
pause
exec m-tuic
