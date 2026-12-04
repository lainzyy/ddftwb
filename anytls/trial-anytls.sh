#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - anytls/trial-anytls.sh — create a 1-day trial AnyTLS user.
DB="/etc/sing-box/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/anytls ]] && DIR=/etc/autoscriptvpn/anytls
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "TRIAL ANYTLS USER"
echo ""
user="trial$(tr -dc 'a-z0-9' < /dev/urandom | head -c 6)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1; do
    user="trial$(tr -dc 'a-z0-9' < /dev/urandom | head -c 6)"
done
pass=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
exp=$(date -d "1 days" +"%Y-%m-%d")
echo "$user $pass $exp" >> "$DB"
user_record "$user" "anytls" "" "$exp" "0" "0"
bash "$DIR/rebuild-config.sh"

ANYTLS_DOMAIN=$(grep -o '^ANYTLS_DOMAIN=.*' /etc/vpn/anytls.conf 2>/dev/null | cut -d= -f2)
[[ -z "$ANYTLS_DOMAIN" ]] && ANYTLS_DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "ANYTLS TRIAL ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s (1 day)\n' "$exp"
printf ' Host/SNI    : %s\n' "$ANYTLS_DOMAIN"
printf ' TCP Port    : 443 (via HAProxy)\n'
printf ' Protocol    : AnyTLS (TLS)\n'
echo ""
echo "Link (import in sing-box / NekoBox / Shadowrocket / Hiddify):"
echo "anytls://${pass}@${ANYTLS_DOMAIN}:443/?sni=${ANYTLS_DOMAIN}#${user}"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-anytls
