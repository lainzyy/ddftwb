#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - wg/wg-del.sh — delete a WireGuard account (numbered list).
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

# Only real peer blocks: the comment directly before a [Peer] header.
# The file header's "# Copyright ..." / "# NOTE: ..." lines are not
# users (v2.47).
mapfile -t users < <(awk '/^# /{ name=$2 } /^\[Peer\]/{ if (name != "") print name; name="" }' /etc/wireguard/wg0.conf 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    echo "No WireGuard users found."
    pause
    exec m-wg
fi
i=1
for u in "${users[@]}"; do printf '  %s) %s\n' "$i" "$u"; ((i++)); done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || { echo "Invalid number."; exit 1; }
[[ "$num" == "0" ]] && exec m-wg
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || { echo "Number out of range."; exit 1; }
user="${users[$((num-1))]}"

read -rp "Delete WireGuard account: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; pause; exec m-wg; }

pubkey=$(grep -A 3 "^# $user$" /etc/wireguard/wg0.conf | grep PublicKey | awk '{print $3}')
[[ -z "$pubkey" ]] && { echo "User not found!"; exit 1; }

sed -i "/^# $user$/,+4d" /etc/wireguard/wg0.conf
rm -f "/etc/wireguard/clients/$user.conf" "/etc/wireguard/clients/$user.png"
user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json"
systemctl restart wg-quick@wg0
echo ""
echo "WireGuard account '$user' deleted successfully!"
if grep -q "^# $user$" /etc/wireguard/wg0.conf; then
    echo "Verified: $user is STILL in wg0.conf — remove it manually."
else
    echo "Verified: $user is no longer in wg0.conf."
fi
pause
exec m-wg
