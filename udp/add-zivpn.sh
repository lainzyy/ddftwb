#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - udp/add-zivpn.sh — add a ZiVPN user.
DB="/etc/zivpn/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/udp ]] && DIR=/etc/autoscriptvpn/udp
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
theme_banner "ADD ZIVPN USER"
echo ""
# ZiVPN must be installed first: without /etc/zivpn the DB write
# below fails silently and the script still prints an account box.
[[ -d /etc/zivpn && -f /etc/zivpn/config.json ]] ||
    {
        theme_err "ZiVPN is not installed — install it first (setup.sh)."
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
read -rp "Expired (days) : " days
[[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || {
    theme_err "Invalid days."
    exit 1
}
exp=$(date -d "$days days" +"%Y-%m-%d")
echo "$user $exp" >>"$DB" || {
    theme_err "Failed to write the ZiVPN database."
    exit 1
}
# A failed record must abort (and roll the DB line back): without
# this the account box below printed success for a user with no
# record, so list/renew/expire never see them.
user_record "$user" "zivpn" "" "$exp" "0" "0" ||
    {
        theme_err "Failed to save the user record."
        sed -i "/^$user /d" "$DB" 2>/dev/null || true
        exit 1
    }
# The account only works once the ZiVPN config carries the new user.
# A failed rebuild must remove the DB line and the record again,
# otherwise list/renew/expire show an account that cannot connect.
if ! bash "$DIR/rebuild-config.sh"; then
    theme_err "The ZiVPN config rebuild failed — the account was not created."
    sed -i "/^$user /d" "$DB" 2>/dev/null || true
    rm -f "/etc/vpn/users/$user.json"
    exit 1
fi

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
