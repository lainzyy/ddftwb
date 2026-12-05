#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - ikev2/del-ikev2.sh — delete an IKEv2 user (numbered list).
DB="/etc/ikev2/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/ikev2 ]] && DIR=/etc/autoscriptvpn/ikev2
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "DELETE IKEV2 USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then theme_err "No IKEv2 users found."; pause; exec m-ikev2; fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $3}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || { theme_err "Invalid number."; exit 1; }
[[ "$num" == "0" ]] && exec m-ikev2
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || { theme_err "Number out of range."; exit 1; }
user="${users[$((num-1))]}"
read -rp "Delete IKEv2 user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; pause; exec m-ikev2; }
sed -i "/^$user /d" "$DB"
user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.locked"
# Drop any GB-locked line for this user, so a re-added username
# cannot inherit a stale lock (see tools/delete-user.sh:64-65).
if [[ -f "${DB}.locked" ]]; then
    sed -i "/^$user[[:space:]]/d" "${DB}.locked" 2>/dev/null || true
fi
bash "$DIR/rebuild-config.sh"
# v2.52: terminate the user's live sessions. Removing the secret
# only stops the next authentication — an established IKE SA lives
# until its 24h lifetime ends. Same logic as
# tools/check-limits.sh (_ikev2_terminate).
if command -v ipsec >/dev/null 2>&1; then
    ipsec statusall 2>/dev/null | grep -E '^[[:space:]]*[^ ]+\[[0-9]+\]: ESTABLISHED ' | while IFS= read -r _line; do
        _id=$(printf '%s' "$_line" | sed -n 's/^[[:space:]]*[^[]*\[\([0-9]*\)\]:.*/\1/p')
        _ident=$(printf '%s' "$_line" | sed -n 's/.*\[\([^]]*\)\][[:space:]]*$/\1/p')
        _conn=$(printf '%s' "$_line" | sed -n 's/^[[:space:]]*\([^[]*\)\[.*/\1/p')
        [[ "$_ident" == "$user" && -n "$_id" && -n "$_conn" ]] || continue
        ipsec down "${_conn}[${_id}]" 2>/dev/null || true
    done
fi
echo ""
echo "Deleted IKEv2 user $user."
if grep -qw "^$user" "$DB" 2>/dev/null; then
    theme_err "Verified: $user is STILL in users.db — remove it manually."
else
    theme_ok "Verified: $user is no longer in /etc/ikev2/users.db."
fi
pause
exec m-ikev2
