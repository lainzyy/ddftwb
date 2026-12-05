#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - anytls/add-anytls.sh — add an AnyTLS user.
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
theme_banner "ADD ANYTLS USER"
echo ""
read -rp "Username       : " user
[[ -z "$user" ]] && { theme_err "Username cannot be empty!"; exit 1; }
valid_username "$user" || { theme_err "Invalid username."; exit 1; }
grep -wq "^$user" "$DB" 2>/dev/null && { theme_err "User already exists!"; exit 1; }
# v2.52 (M1): one username, one protocol — refuse a name already
# used by another protocol's record, like xray_add_user does.
if [[ -f "$USERS_DIR/$user.json" ]]; then
    _rp=$(user_field "$user" protocol)
    if [[ -n "$_rp" && "$_rp" != "anytls" ]]; then
        theme_err "User $user already exists as a $_rp user."
        exit 1
    fi
fi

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
# v2.52 (M3): the .db directory may not exist yet (protocol never
# installed) — create it before appending, and check the write.
mkdir -p "$(dirname "$DB")"
touch "$DB" || { theme_err "Cannot write $DB."; exit 1; }
echo "$user $pass $exp" >> "$DB" || { theme_err "Failed to write $DB."; exit 1; }
user_record "$user" "anytls" "" "$exp" "0" "0" || {
    sed -i "/^$user /d" "$DB"
    theme_err "Failed to write the user record."
    exit 1
}
# v2.52 (M2): a failed rebuild must abort and roll back, and the
# user must be present in the live config before we print success.
if ! bash "$DIR/rebuild-config.sh"; then
    sed -i "/^$user /d" "$DB"
    user_delete_record "$user"
    theme_err "Failed to rebuild the AnyTLS config — the user was not added."
    exit 1
fi
if ! _db_user_live "anytls" "$user"; then
    sed -i "/^$user /d" "$DB"
    user_delete_record "$user"
    theme_err "The user is not in the live AnyTLS config — the user was not added."
    exit 1
fi

ANYTLS_DOMAIN=$(grep -o '^ANYTLS_DOMAIN=.*' /etc/vpn/anytls.conf 2>/dev/null | cut -d= -f2)
[[ -z "$ANYTLS_DOMAIN" ]] && ANYTLS_DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
# The domain file may exist but be empty (cat then succeeds, so the
# fallback above never runs) — trim, retry the public IP, and fail
# clearly instead of printing a link with an empty host.
ANYTLS_DOMAIN=$(printf '%s' "$ANYTLS_DOMAIN" | tr -d '[:space:]')
[[ -z "$ANYTLS_DOMAIN" ]] && ANYTLS_DOMAIN=$(get_public_ip 2>/dev/null | tr -d '[:space:]' || true)
[[ -n "$ANYTLS_DOMAIN" && "$ANYTLS_DOMAIN" != "N/A" ]] || { theme_err "Domain is not set (empty /etc/vpn/anytls.conf and /etc/xray/domain, and no public IP found) — account $user was created but no link can be shown. Set the domain and show the account again."; exit 1; }
clear
theme_banner "ANYTLS ACCOUNT"
printf ' Username    : %s\n' "$user"
printf ' Password    : %s\n' "$pass"
printf ' Expired On  : %s\n' "$exp"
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
