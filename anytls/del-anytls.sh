#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - anytls/del-anytls.sh — delete an AnyTLS user (numbered list).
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
theme_banner "DELETE ANYTLS USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then theme_err "No AnyTLS users found."; pause; exec m-anytls; fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $3}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || { theme_err "Invalid number."; exit 1; }
[[ "$num" == "0" ]] && exec m-anytls
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || { theme_err "Number out of range."; exit 1; }
user="${users[$((num-1))]}"
read -rp "Delete AnyTLS user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; pause; exec m-anytls; }
# v2.52 (M2): keep the deleted line and the record fields so a
# failed rebuild can roll the user back instead of leaving them
# half-deleted (gone from the .db, still live in the service).
old_line=$(grep "^$user " "$DB" 2>/dev/null | head -n1)
old_uuid=$(user_field "$user" uuid)
old_exp=$(user_field "$user" expiry)
old_gb=$(user_field "$user" data_limit_gb)
old_conn=$(user_field "$user" conn_limit)
old_proto=$(user_field "$user" protocol)
[[ -n "$old_proto" ]] || old_proto="anytls"
sed -i "/^$user /d" "$DB"
user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json"
if ! bash "$DIR/rebuild-config.sh"; then
    [[ -n "$old_line" ]] && echo "$old_line" >> "$DB"
    user_record "$user" "$old_proto" "$old_uuid" "${old_exp:-unlimited}" "${old_gb:-0}" "${old_conn:-0}"
    theme_err "Failed to rebuild the AnyTLS config — the user was NOT deleted."
    exit 1
fi
echo ""
echo "Deleted AnyTLS user $user."
if grep -qw "^$user" "$DB" 2>/dev/null; then
    theme_err "Verified: $user is STILL in users.db — remove it manually."
else
    theme_ok "Verified: $user is no longer in /etc/sing-box/users.db."
fi
# v2.52 (M2): the .db check above is not enough — also verify
# against the live config.
if _db_user_live "anytls" "$user"; then
    theme_err "Verified: $user is STILL in the live config — remove it manually."
    exit 1
fi
pause
exec m-anytls
