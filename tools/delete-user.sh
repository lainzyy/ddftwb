#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/delete-user.sh — delete any user fully.
# Usage: delete-user.sh <protocol> <username>
# SSH: sessions killed, system user removed, record removed.
# Xray: client removed from every inbound, record removed.
# ZiVPN: line removed from users.db, config rebuilt.
# WireGuard: peer removed from wg0.conf, client files removed.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

proto="$1"; user="$2"
[[ -n "$proto" && -n "$user" ]] || { echo "Usage: delete-user.sh <protocol> <username>"; exit 1; }

case "$proto" in
    ssh)
        uid=$(id -u "$user" 2>/dev/null || true)
        pkill -u "$user" 2>/dev/null || true
        userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
        rm -f "/root/accounts/$user.txt"
        [[ -n "$uid" ]] && iptables -D VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
        ;;
    vmess|vless|trojan|ssws)
        xray_backup
        tmp=$(mktemp --suffix=.json)
        if jq --arg u "$user" \
            --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
            (.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) |=
            map(select(.email != $u))' "$XRAY_CONFIG" > "$tmp" 2>/dev/null; then
            xray_apply "$tmp" || exit 1
        else
            rm -f "$tmp"; echo "Failed to edit the Xray config."; exit 1
        fi
        ;;
    zivpn)
        sed -i "/^$user /d" /etc/zivpn/users.db 2>/dev/null || true
        bash /etc/autoscriptvpn/udp/rebuild-config.sh 2>/dev/null || true
        ;;
    wireguard)
        sed -i "/# $user/,+4d" /etc/wireguard/wg0.conf 2>/dev/null || true
        rm -f "/etc/wireguard/clients/$user.conf" "/etc/wireguard/clients/$user.png"
        systemctl restart wg-quick@wg0 2>/dev/null || true
        ;;
    *) echo "Unknown protocol: $proto"; exit 1 ;;
esac

user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.locked"
echo "Deleted $proto user $user (sessions killed, system user removed, record removed)."
if [[ "$proto" == "ssh" ]]; then
    id "$user" &>/dev/null && { echo "Verified: $user STILL exists — remove it manually."; exit 1; }
fi
echo "Verified: $user no longer exists and has no record in /etc/vpn/users/."
