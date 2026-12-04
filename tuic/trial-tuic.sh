#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tuic/trial-tuic.sh — create a 1-day trial TUIC user.
DB="/etc/sing-box/tuic-users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/tuic ]] && DIR=/etc/autoscriptvpn/tuic
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "TRIAL TUIC USER"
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
user_record "$user" "tuic" "$uuid" "$exp" "0" "0"
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "TUIC TRIAL ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' UUID        : %s\n' "$uuid"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s (1 day)\n' "$exp"
printf ' Host/IP     : %s\n' "$DOMAIN"
printf ' UDP Port    : 9443\n'
printf ' SNI         : %s\n' "$DOMAIN"
printf ' Protocol    : TUIC (QUIC/UDP)\n'
echo ""
echo "Link (import in Hiddify / NekoBox / sing-box / Clash Meta):"
echo "tuic://${uuid}:${pass}@${DOMAIN}:9443?congestion_control=bbr&alpn=h3&sni=${DOMAIN}&udp_relay_mode=native&allow_insecure=0#${user}"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-tuic
