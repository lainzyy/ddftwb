#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - udp/trial-zivpn.sh — 1-day trial ZiVPN user.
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
theme_banner "TRIAL ZIVPN USER"
echo ""
# ZiVPN must be installed first (see add-zivpn.sh).
[[ -d /etc/zivpn && -f /etc/zivpn/config.json ]] ||
    {
        theme_err "ZiVPN is not installed — install it first (setup.sh)."
        exit 1
    }
user="trial$(date +%H%M%S)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1 || grep -qw "^$user" "$DB" 2>/dev/null; do
    user="trial$(date +%H%M%S)"
done
exp=$(date -d "1 day" +%Y-%m-%d)
echo "$user $exp" >>"$DB" || {
    theme_err "Failed to write the ZiVPN database."
    exit 1
}
user_record "$user" "zivpn" "" "$exp" "1" "1" ||
    {
        theme_err "Failed to save the user record."
        sed -i "/^$user /d" "$DB" 2>/dev/null || true
        exit 1
    }
# Same rollback as add-zivpn.sh: a trial that never reached the
# ZiVPN config must not linger as a half-created account.
if ! bash "$DIR/rebuild-config.sh"; then
    theme_err "The ZiVPN config rebuild failed — the trial account was not created."
    sed -i "/^$user /d" "$DB" 2>/dev/null || true
    rm -f "/etc/vpn/users/$user.json"
    exit 1
fi
DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
echo "Username : $user"
echo "Password : $user"
echo "Expired  : $exp (trial: 1 GB, 1 connection)"
echo "Host     : $DOMAIN"
echo "UDP Port : 5667"
echo ""
pause
exec m-zivpn
