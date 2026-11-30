#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - udp/add-zivpn.sh — add a ZiVPN user.
DB="/etc/zivpn/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/udp ]] && DIR=/etc/autoscriptvpn/udp
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "ADD ZIVPN USER"
echo ""
read -rp "Username       : " user
[[ -z "$user" ]] && { theme_err "Username cannot be empty!"; exit 1; }
valid_username "$user" || { theme_err "Invalid username."; exit 1; }
grep -wq "^$user" "$DB" 2>/dev/null && { theme_err "User already exists!"; exit 1; }
read -rp "Expired (days) : " days
[[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || { theme_err "Invalid days."; exit 1; }
exp=$(date -d "$days days" +"%Y-%m-%d")
echo "$user $exp" >> "$DB"
user_record "$user" "zivpn" "" "$exp" "0" "0"
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "ZIVPN ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Expired On  : %s\n' "$exp"
printf ' Host/IP     : %s\n' "$DOMAIN"
printf ' UDP Port    : 5667\n'
printf ' Password    : %s\n' "$user"
printf ' Protocol    : UDP\n'
printf ' OBFS        : zivpn\n'
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-zivpn
