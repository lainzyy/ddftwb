#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ikev2/trial-ikev2.sh — create a 1-day trial IKEv2 user.
DB="/etc/ikev2/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/ikev2 ]] && DIR=/etc/autoscriptvpn/ikev2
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
theme_banner "TRIAL IKEV2 USER"
echo ""
# IKEv2 must be installed first (see add-ikev2.sh).
[[ -d /etc/ikev2 && -f /etc/ikev2/users.db ]] ||
    {
        theme_err "IKEv2 is not installed — install it first (setup.sh)."
        exit 1
    }
user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1 || grep -qw "^$user" "$DB" 2>/dev/null; do
    user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
done
pass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)
exp=$(date -d "1 days" +"%Y-%m-%d")
echo "$user $pass $exp" >>"$DB" || {
    theme_err "Failed to write the IKEv2 database."
    exit 1
}
user_record "$user" "ikev2" "" "$exp" "1" "1" ||
    {
        theme_err "Failed to save the user record."
        sed -i "/^$user /d" "$DB" 2>/dev/null || true
        exit 1
    }
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "IKEV2 TRIAL ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s (1 day)\n' "$exp"
printf ' Server      : %s\n' "$DOMAIN"
printf ' UDP Ports   : 500 + 4500\n'
printf ' Protocol    : IKEv2/IPsec (EAP-MSCHAPv2)\n'
echo ""
echo "Setup (no app needed — use the built-in VPN):"
echo " iOS:     Settings > General > VPN > Add VPN Configuration > IKEv2"
echo "          Server: $DOMAIN | Remote ID: $DOMAIN | Username/Password above"
echo " Android: Settings > VPN > + > IKEv2/IPsec MSCHAPv2 | Server: $DOMAIN"
echo " Windows: Settings > Network > VPN > Add VPN | Provider: Windows (built-in)"
echo "          Server: $DOMAIN | VPN type: IKEv2 | Username/Password above"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-ikev2
