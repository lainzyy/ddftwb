#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - juicity/trial-juicity.sh — create a 1-day trial Juicity user.
DB="/etc/juicity/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/juicity ]] && DIR=/etc/autoscriptvpn/juicity
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "TRIAL JUICITY USER"
echo ""
user="trial$(tr -dc 'a-z0-9' < /dev/urandom | head -c 6)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1; do
    user="trial$(tr -dc 'a-z0-9' < /dev/urandom | head -c 6)"
done
pass=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
uuid=$(cat /proc/sys/kernel/random/uuid)
exp=$(date -d "1 days" +"%Y-%m-%d")
echo "$user $uuid $pass $exp" >> "$DB"
user_record "$user" "juicity" "$uuid" "$exp" "0" "0"
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "JUICITY TRIAL ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' UUID        : %s\n' "$uuid"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s (1 day)\n' "$exp"
printf ' Host/IP     : %s\n' "$DOMAIN"
printf ' UDP Port    : 8443\n'
printf ' SNI         : %s\n' "$DOMAIN"
printf ' Protocol    : Juicity (QUIC/UDP)\n'
echo ""
echo "Link (import in Shadowrocket / NekoBox / Stash):"
echo "juicity://${uuid}:${pass}@${DOMAIN}:8443?congestion_control=bbr&sni=${DOMAIN}#${user}"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-juicity
