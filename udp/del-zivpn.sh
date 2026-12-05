#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - udp/del-zivpn.sh — delete a ZiVPN user (numbered list).
DB="/etc/zivpn/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/udp ]] && DIR=/etc/autoscriptvpn/udp
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "DELETE ZIVPN USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then theme_err "No ZiVPN users found."; pause; exec m-zivpn; fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $2}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || { theme_err "Invalid number."; exit 1; }
[[ "$num" == "0" ]] && exec m-zivpn
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || { theme_err "Number out of range."; exit 1; }
user="${users[$((num-1))]}"
read -rp "Delete ZiVPN user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; pause; exec m-zivpn; }
sed -i "/^$user /d" "$DB"
user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.locked"
# Drop any GB-locked line for this user, so a re-added username
# cannot inherit a stale lock (see tools/delete-user.sh:64-65).
if [[ -f "${DB}.locked" ]]; then
    sed -i "/^$user[[:space:]]/d" "${DB}.locked" 2>/dev/null || true
fi
bash "$DIR/rebuild-config.sh"
echo ""
echo "Deleted ZiVPN user $user."
if grep -qw "^$user" "$DB" 2>/dev/null; then
    theme_err "Verified: $user is STILL in users.db — remove it manually."
else
    theme_ok "Verified: $user is no longer in /etc/zivpn/users.db."
fi
pause
exec m-zivpn
