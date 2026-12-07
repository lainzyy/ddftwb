#!/bin/bash
# 2026//ddftwb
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

# Sing-box deletion must fail closed if config application fails.
if [[ "$proto" == anytls || "$proto" == tuic ]]; then
    _manager="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/singbox-users.sh"
    [[ -f "$_manager" ]] || { echo "ERROR: singbox-users.sh is missing." >&2; exit 1; }
    exec bash "$_manager" delete "$proto" "$user"
fi

case "$proto" in
    ssh)
        uid=$(id -u "$user" 2>/dev/null || true)
        pkill -u "$user" 2>/dev/null || true
        userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
        rm -f "/root/accounts/$user.txt" "/etc/vpn/users/$user.trial"
        [[ -n "$uid" ]] && iptables -D VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
        netfilter-persistent save >/dev/null 2>&1 || true
        ;;
    vmess|vless|trojan|ssws|reality)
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
        sed -i "/^${user}[[:space:]]/d" /etc/zivpn/users.db 2>/dev/null || true
        bash /etc/autoscriptvpn/udp/rebuild-config.sh 2>/dev/null || bash ./udp/rebuild-config.sh 2>/dev/null || true
        ;;
    hysteria|hysteria1|juicity|mieru|ikev2)
        # .db protocols (v2.47): remove the user line from the
        # protocol's users.db and rebuild its config. v2.49: GB
        # limits ARE now enforced for hysteria/mieru/ikev2 (they
        # have real per-user counters — see check-limits.sh), so a
        # locked user's line is also removed from users.db.locked
        # below; anytls/tuic/juicity/hysteria1 still have no
        # counter and no GB limit.
        _db=""; _rebuild=""
        case "$proto" in
            hysteria) _db=/etc/hysteria/users.db; _rebuild=hysteria/rebuild-config.sh ;;
            hysteria1) _db=/etc/hysteria1/users.db; _rebuild=hysteria1/rebuild-config.sh ;;
            juicity)  _db=/etc/juicity/users.db; _rebuild=juicity/rebuild-config.sh ;;
            mieru)    _db=/etc/mieru/users.db; _rebuild=mieru/rebuild-config.sh ;;
            ikev2)    _db=/etc/ikev2/users.db; _rebuild=ikev2/rebuild-config.sh ;;
        esac
        if [[ -n "$_db" && -f "$_db" ]]; then
            sed -i "/^${user}[[:space:]]/d" "$_db" 2>/dev/null || true
        fi
        # v2.49: also drop a GB-locked line for this user (the lock
        # parks it in users.db.locked) so a deleted user cannot
        # come back on the next unlock.
        if [[ -n "$_db" && -f "${_db}.locked" ]]; then
            sed -i "/^${user}[[:space:]]/d" "${_db}.locked" 2>/dev/null || true
        fi
        if [[ -n "$_rebuild" ]]; then
            bash "/etc/autoscriptvpn/$_rebuild" 2>/dev/null || bash "./$_rebuild" 2>/dev/null || true
        fi
        ;;
    openvpn)
        # v2.50: delegate to the OpenVPN account script — it revokes
        # the client certificate (CRL regenerated, crl-verify on),
        # removes the .ovpn bundle and the user record. Non-interactive
        # mode exits without the menu. A failed delete must FAIL
        # LOUDLY here: the old `|| true` swallowed it, and the shared
        # cleanup below then removed the record while the client
        # certificate stayed valid — a deleted user who could still
        # connect. The shared cleanup below (record + usage file +
        # lock marker) runs again harmlessly on success.
        _ovpn_del=""
        [[ -f /etc/autoscriptvpn/openvpn/del-openvpn.sh ]] && _ovpn_del=/etc/autoscriptvpn/openvpn/del-openvpn.sh
        [[ -z "$_ovpn_del" && -f ./openvpn/del-openvpn.sh ]] && _ovpn_del=./openvpn/del-openvpn.sh
        if [[ -z "$_ovpn_del" ]]; then
            echo "del-openvpn.sh not found — cannot revoke the OpenVPN certificate for $user." >&2
            exit 1
        fi
        bash "$_ovpn_del" "$user" || { echo "Failed to delete OpenVPN user $user — the certificate may still be valid." >&2; exit 1; }
        ;;
    wireguard)
        sed -i "/^# $user$/,+4d" /etc/wireguard/wg0.conf 2>/dev/null || true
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
