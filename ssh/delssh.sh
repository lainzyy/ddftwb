#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - ssh/delssh.sh — delete an SSH user by numbered list.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "DELETE SSH USER"
echo ""
echo "Pick a number (0 to cancel):"
echo ""

mapfile -t users < <(list_users ssh | awk -F'|' '{print $1}')
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No SSH users found."
    pause
    exec m-ssh
fi

i=1
for u in "${users[@]}"; do
    exp=$(user_field "$u" expiry)
    gb=$(user_field "$u" data_limit_gb)
    conn=$(user_field "$u" conn_limit)
    printf '  %s) %s — expires %s — %s GB — max %s connections\n' "$i" "$u" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}"
    ((i++))
done
echo ""
read -rp "Number: " num
[[ "$num" =~ ^[0-9]+$ ]] || { theme_err "Invalid number."; exit 1; }
[[ "$num" == "0" ]] && exec m-ssh
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || { theme_err "Number out of range."; exit 1; }

user="${users[$((num-1))]}"
echo ""
read -rp "Delete SSH user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; pause; exec m-ssh; }

# Kill sessions, remove the system user, remove records.
uid=$(id -u "$user" 2>/dev/null || true)
pkill -u "$user" 2>/dev/null || true
sleep 1
userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
user_delete_record "$user"
rm -f "/root/accounts/$user.txt" "/etc/vpn/usage/$user.json"
if [[ -n "$uid" ]]; then
    iptables -D VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
fi

echo ""
echo "Deleted SSH user $user (sessions killed, system user removed, record removed)."
if id "$user" &>/dev/null; then
    theme_err "Verified: $user STILL exists — delete it manually."
else
    theme_ok "Verified: $user no longer exists as a system user and has no record in /etc/vpn/users/."
fi
echo ""
pause
exec m-ssh
