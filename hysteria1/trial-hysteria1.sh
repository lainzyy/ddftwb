#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - hysteria1/trial-hysteria1.sh — create a 1-day trial Hysteria1 user.
DB="/etc/hysteria1/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/hysteria1 ]] && DIR=/etc/autoscriptvpn/hysteria1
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
theme_banner "TRIAL HYSTERIA1 USER"
echo ""
user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1; do
    user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
done
pass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)
exp=$(date -d "1 days" +"%Y-%m-%d")
# v2.52 (M3): the .db directory may not exist yet (protocol never
# installed) — create it before appending, and check the write.
mkdir -p "$(dirname "$DB")"
touch "$DB" || {
    theme_err "Cannot write $DB."
    exit 1
}
echo "$user $pass $exp" >>"$DB" || {
    theme_err "Failed to write $DB."
    exit 1
}
user_record "$user" "hysteria1" "" "$exp" "0" "0" || {
    sed -i "/^$user /d" "$DB"
    theme_err "Failed to write the user record."
    exit 1
}
# v2.52 (M2): a failed rebuild must abort and roll back, and the
# user must be present in the live config before we print success.
if ! bash "$DIR/rebuild-config.sh"; then
    sed -i "/^$user /d" "$DB"
    user_delete_record "$user"
    theme_err "Failed to rebuild the Hysteria1 config — the user was not added."
    exit 1
fi
if ! _db_user_live "hysteria1" "$user"; then
    sed -i "/^$user /d" "$DB"
    user_delete_record "$user"
    theme_err "The user is not in the live Hysteria1 config — the user was not added."
    exit 1
fi

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
# The domain file may exist but be empty (cat then succeeds, so the
# fallback above never runs) — trim, retry the public IP, and fail
# clearly instead of printing a link with an empty host.
DOMAIN=$(printf '%s' "$DOMAIN" | tr -d '[:space:]')
[[ -z "$DOMAIN" ]] && DOMAIN=$(get_public_ip 2>/dev/null | tr -d '[:space:]' || true)
[[ -n "$DOMAIN" && "$DOMAIN" != "N/A" ]] || {
    theme_err "Domain is not set (empty /etc/xray/domain and no public IP found) — account $user was created but no link can be shown. Set the domain and show the account again."
    exit 1
}
OBFS=$(cat /etc/hysteria1/obfs.secret 2>/dev/null | tr -d '[:space:]')
[[ -n "$OBFS" ]] || {
    theme_err "Obfs password file is missing (/etc/hysteria1/obfs.secret) — account $user was created but no link can be shown. Re-run the Hysteria1 installer."
    exit 1
}
clear
theme_banner "HYSTERIA1 TRIAL ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Password    : %s\n' "$pass"
printf ' Obfs Pass   : %s\n' "$OBFS"
printf ' Expired On  : %s (1 day)\n' "$exp"
printf ' Host/IP     : %s\n' "$DOMAIN"
printf ' UDP Port    : 2005\n'
printf ' SNI         : %s\n' "$DOMAIN"
printf ' Protocol    : Hysteria1 (QUIC/UDP, Salamander obfs)\n'
echo ""
echo "Link (import in Hiddify / NekoBox):"
echo "hysteria://${DOMAIN}:2005?protocol=udp&auth=${pass}&peer=${DOMAIN}&insecure=0&upmbps=100&downmbps=100&alpn=hysteria&obfs=salamander&obfsParam=${OBFS}#${user}"
theme_end
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-hysteria1
