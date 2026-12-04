#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - juicity/add-juicity.sh — add a Juicity user.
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
theme_banner "ADD JUICITY USER"
echo ""
read -rp "Username       : " user
[[ -z "$user" ]] && { theme_err "Username cannot be empty!"; exit 1; }
valid_username "$user" || { theme_err "Invalid username."; exit 1; }
grep -wq "^$user" "$DB" 2>/dev/null && { theme_err "User already exists!"; exit 1; }
read -rp "Password (empty = generate one): " pass
if [[ -z "$pass" ]]; then
    pass=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
    echo "Generated password: $pass"
fi
# v2.48: the .db record is space-separated ("user pass expiry"), so a
# password with a space or | & / breaks the record (and renew's sed).
valid_password "$pass" || { theme_err "Password must be letters and digits only (no spaces or special characters)."; exit 1; }
read -rp "Expired (days) : " days
[[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || { theme_err "Invalid days."; exit 1; }
exp=$(date -d "$days days" +"%Y-%m-%d")
uuid=$(cat /proc/sys/kernel/random/uuid)
echo "$user $uuid $pass $exp" >> "$DB"
user_record "$user" "juicity" "$uuid" "$exp" "0" "0"
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "JUICITY ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' UUID        : %s\n' "$uuid"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s\n' "$exp"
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
