#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ikev2/add-ikev2.sh — add an IKEv2 user.
# IKEv2 needs NO app: iOS, Android, Windows and macOS all
# have a native IKEv2 client built in. The account is just
# a username + password; the client setup is shown below.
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
theme_banner "ADD IKEV2 USER"
echo ""
# IKEv2 must be installed first: without /etc/ikev2 the DB write
# below fails silently and the script still prints an account box.
[[ -d /etc/ikev2 && -f /etc/ikev2/users.db ]] ||
    {
        theme_err "IKEv2 is not installed — install it first (setup.sh)."
        exit 1
    }
read -rp "Username       : " user
[[ -z "$user" ]] && {
    theme_err "Username cannot be empty!"
    exit 1
}
valid_username "$user" || {
    theme_err "Invalid username."
    exit 1
}
grep -wq "^$user" "$DB" 2>/dev/null && {
    theme_err "User already exists!"
    exit 1
}
read -rsp "Password (empty = generate one): " pass
echo
if [[ -z "$pass" ]]; then
    pass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)
    echo "Generated password: $pass"
fi
# v2.48: the .db record is space-separated ("user pass expiry"), so a
# password with a space or | & / breaks the record (and renew's sed).
valid_password "$pass" || {
    theme_err "Password must be letters and digits only (no spaces or special characters)."
    exit 1
}
read -rp "Expired (days) : " days
[[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || {
    theme_err "Invalid days."
    exit 1
}
exp=$(date -d "$days days" +"%Y-%m-%d")
echo "$user $pass $exp" >>"$DB" || {
    theme_err "Failed to write the IKEv2 database."
    exit 1
}
# A failed record must abort (and roll the DB line back): without
# this the account box below printed success for a user with no
# record, so list/renew/expire never see them.
user_record "$user" "ikev2" "" "$exp" "0" "0" ||
    {
        theme_err "Failed to save the user record."
        sed -i "/^$user /d" "$DB" 2>/dev/null || true
        exit 1
    }
bash "$DIR/rebuild-config.sh"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
clear
theme_banner "IKEV2 ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s\n' "$exp"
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
echo " macOS:   System Settings > Network > + > VPN > IKEv2 | Server: $DOMAIN"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-ikev2
