#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/renew.sh — renew any user by days.
# Usage: renew.sh <protocol> <username> <days>
# Protocol: vmess|vless|trojan|ssws|reality|ssh|zivpn|wireguard|hysteria|anytls|juicity|mieru|tuic|ikev2
# Rule: new expiry = current expiry + days; if already expired
# or unlimited, new expiry = today + days.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

proto="$1"; user="$2"; days="$3"
[[ -n "$proto" && -n "$user" && "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] \
    || { echo "Usage: renew.sh <protocol> <username> <days>"; exit 1; }

old_exp=$(user_field "$user" expiry)
if [[ -z "$old_exp" || "$old_exp" == "unlimited" ]]; then
    base=$(date +%F)
elif date -d "$old_exp" +%s >/dev/null 2>&1 && (( $(date -d "$old_exp" +%s) > $(date +%s) )); then
    base="$old_exp"
else
    base=$(date +%F)
fi
new_exp=$(date -d "$base + $days days" +%Y-%m-%d)

case "$proto" in
    ssh)
        chage -E "$new_exp" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null \
            || { echo "Failed to update the account expiry."; exit 1; }
        ;;
    zivpn)
        sed -i "s/^$user .*/$user $new_exp/" /etc/zivpn/users.db 2>/dev/null || true
        ;;
    vmess|vless|trojan|ssws|reality|wireguard|hysteria|anytls|juicity|mieru|tuic|ikev2)
        # Expiry lives in the record only for these protocols (v2.47).
        # For the .db protocols the users.db expiry line is updated by
        # that protocol's own renew-*.sh; this tool updates the record.
        : # expiry lives in the record only for these protocols
        ;;
    *) echo "Unknown protocol: $proto"; exit 1 ;;
esac

uuid=$(user_field "$user" uuid)
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
user_record "$user" "$proto" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}"
echo "Renewed: $user ($old_exp -> $new_exp)."
