#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/expire-accounts.sh
#  Removes expired accounts. Usage:
#    expire-accounts.sh           (all protocols)
#    expire-accounts.sh ssh       (SSH only)
#    expire-accounts.sh xray      (Xray only)
#    expire-accounts.sh zivpn     (ZiVPN only)
#  Rule: expiry is taken from the user record in
#  /etc/vpn/users/<user>.json. "unlimited" never expires.
#  SSH: sessions killed, system user removed, record removed.
#  Xray: client removed from every inbound, record removed.
#  ZiVPN: line removed from users.db, config rebuilt.
# ==========================================================
set -u
SCOPE="${1:-all}"
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

now=$(date +%s)
removed=0

for rec in "$USERS_DIR"/*.json; do
    [[ -f "$rec" ]] || continue
    user=$(basename "$rec" .json)
    proto=$(user_field "$user" protocol)
    exp=$(user_field "$user" expiry)
    [[ -z "$exp" || "$exp" == "unlimited" ]] && continue
    date -d "$exp" +%s >/dev/null 2>&1 || continue
    # v2.48: expiry is a date, not a timestamp — the account lives
    # until the END of its expiry day (23:59:59), not from 00:00.
    (( $(date -d "$exp 23:59:59" +%s) >= now )) && continue

    case "$SCOPE" in
        ssh)   [[ "$proto" == "ssh" ]] || continue ;;
        xray)  [[ "$proto" =~ ^(vmess|vless|trojan|ssws|reality)$ ]] || continue ;;
        zivpn) [[ "$proto" == "zivpn" ]] || continue ;;
    esac

    case "$proto" in
        ssh)
            _uid=$(id -u "$user" 2>/dev/null || true)
            pkill -u "$user" 2>/dev/null || true
            userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
            # v2.48: also drop the stale VPNACCT iptables rule (delssh
            # and delete-user.sh already do; this sweep did not) + save.
            if [[ -n "$_uid" ]]; then
                iptables -D VPNACCT -m owner --uid-owner "$_uid" -j RETURN 2>/dev/null || true
                netfilter-persistent save >/dev/null 2>&1 || true
            fi
            rm -f "/root/accounts/$user.txt" "/etc/vpn/users/$user.trial"
            echo "Expired: removed SSH user $user (expired $exp)."
            ;;
        # Xray protocols: remove the client (by email = username) from
        # every inbound carrying it. A "reality" user is a VLESS user,
        # so xray_tags_for reality returns the vless tags.
        vmess|vless|trojan|ssws|reality)
            # v2.48: batch — collect, apply once after the loop.
            _XRAY_REMOVE="${_XRAY_REMOVE} $user"
            _XRAY_PROTOS="${_XRAY_PROTOS} $proto"
            echo "Expired: removing $proto user $user (expired $exp)."
            ;;
        zivpn)
            sed -i "/^$user /d" /etc/zivpn/users.db 2>/dev/null || true
            _REBUILD_ZIVPN=zivpn  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed ZiVPN user $user (expired $exp)."
            ;;
        hysteria)
            sed -i "/^$user /d" /etc/hysteria/users.db 2>/dev/null || true
            _REBUILD_HYSTERIA=hysteria  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed Hysteria2 user $user (expired $exp)."
            ;;
        anytls)
            sed -i "/^$user /d" /etc/sing-box/users.db 2>/dev/null || true
            _REBUILD_ANYTLS=anytls  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed AnyTLS user $user (expired $exp)."
            ;;
        juicity)
            sed -i "/^$user /d" /etc/juicity/users.db 2>/dev/null || true
            _REBUILD_JUICITY=juicity  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed Juicity user $user (expired $exp)."
            ;;
        mieru)
            sed -i "/^$user /d" /etc/mieru/users.db 2>/dev/null || true
            _REBUILD_MIERU=mieru  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed Mieru user $user (expired $exp)."
            ;;
        tuic)
            sed -i "/^$user /d" /etc/sing-box/tuic-users.db 2>/dev/null || true
            _REBUILD_TUIC=tuic  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed TUIC user $user (expired $exp)."
            ;;
        ikev2)
            sed -i "/^$user /d" /etc/ikev2/users.db 2>/dev/null || true
            _REBUILD_IKEV2=ikev2  # v2.48: batch — one rebuild after the loop
            echo "Expired: removed IKEv2 user $user (expired $exp)."
            ;;
        wireguard)
            sed -i "/# $user/,+4d" /etc/wireguard/wg0.conf 2>/dev/null || true
            rm -f "/etc/wireguard/clients/$user.conf"
            _WG_RESTART=1  # v2.48: batch — one restart after the loop
            echo "Expired: removed WireGuard user $user (expired $exp)."
            ;;
    esac
    user_delete_record "$user"
    rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
    removed=$((removed + 1))
done

# ---------- batch apply (v2.48): one validate + one restart per service ----------
if [[ -n "${_XRAY_REMOVE:-}" ]]; then
    xray_backup
    tmp=$(mktemp --suffix=.json)
    # Build one jq program removing every collected user from its
    # protocol's inbounds (tags are per-user; duplicates are harmless).
    _jq_prog=""
    for _u in $_XRAY_REMOVE; do
        _p=$(printf '%s' "$_XRAY_PROTOS" | awk '{print $1}'); _XRAY_PROTOS="${_XRAY_PROTOS#* }"
        _tags=$(printf '%s' "$(xray_tags_for "$_p")" | jq -R 'split(" ")')
        _jq_prog="$_jq_prog | (.inbounds[] | select(.tag as \$t | $_tags | index(\$t)) | .settings.clients) |= map(select(.email != \"$_u\"))"
    done
    _jq_prog="${_jq_prog# | }"
    if jq "$_jq_prog" "$XRAY_CONFIG" > "$tmp" 2>/dev/null; then
        xray_apply "$tmp" || echo "WARNING: Xray config apply failed after batch expiry removal."
    else
        rm -f "$tmp"; echo "WARNING: could not build the batched Xray config — expired Xray users were NOT removed from the config."
    fi
fi
for _rb in zivpn hysteria anytls juicity mieru tuic ikev2; do
    _var="_REBUILD_${_rb^^}"
    [[ -n "${!_var:-}" ]] || continue
    case "$_rb" in
        zivpn)    bash /etc/autoscriptvpn/udp/rebuild-config.sh 2>/dev/null || true ;;
        hysteria) bash /etc/autoscriptvpn/hysteria/rebuild-config.sh 2>/dev/null || true ;;
        anytls)   bash /etc/autoscriptvpn/anytls/rebuild-config.sh 2>/dev/null || true ;;
        juicity)  bash /etc/autoscriptvpn/juicity/rebuild-config.sh 2>/dev/null || true ;;
        mieru)    bash /etc/autoscriptvpn/mieru/rebuild-config.sh 2>/dev/null || true ;;
        tuic)     bash /etc/autoscriptvpn/tuic/rebuild-config.sh 2>/dev/null || true ;;
        ikev2)    bash /etc/autoscriptvpn/ikev2/rebuild-config.sh 2>/dev/null || true ;;
    esac
done
if [[ -n "${_WG_RESTART:-}" ]]; then
    systemctl restart wg-quick@wg0 2>/dev/null || true
fi

echo "Expired accounts removed: $removed"
exit 0
