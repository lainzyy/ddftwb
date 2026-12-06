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
case "$SCOPE" in
    all|ssh|xray|zivpn) ;;
    *) echo "Unknown scope: '$SCOPE' (expected: all, ssh, xray, zivpn)." >&2; exit 1 ;;
esac
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

now=$(date +%s)
removed=0
# v2.52: batch collectors MUST be initialised here — under `set -u`
# the first append ("${_XRAY_REMOVE} $user") aborts the whole script
# (same latent bug check-limits.sh fixed for its own batches).
_XRAY_REMOVE=""; _XRAY_PROTOS=""; _XRAY_DEFERRED=""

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
            # v2.52: anchored pattern — the old unanchored "/# $user/"
            # deleted the wrong peer when one username was a prefix of
            # another (e.g. "ab" vs "abc"); same form as wg-del.sh.
            sed -i "/^# $user$/,+4d" /etc/wireguard/wg0.conf 2>/dev/null || true
            rm -f "/etc/wireguard/clients/$user.conf"
            _WG_RESTART=1  # v2.48: batch — one restart after the loop
            echo "Expired: removed WireGuard user $user (expired $exp)."
            ;;
        openvpn)
            # v2.49: batch — collect, revoke + one CRL rebuild after the
            # loop (per-user ovpn_revoke would restart OpenVPN once per
            # expired user). The .ovpn bundle is removed now; the record
            # and usage file are removed by the shared code below.
            _OVPN_EXPIRE="${_OVPN_EXPIRE:-} $user"
            rm -f "/root/accounts/$user.ovpn"
            echo "Expired: removing OpenVPN user $user (expired $exp)."
            ;;
    esac
    # v2.49: also drop a GB-locked line for this user (check-limits.sh
    # parks it in users.db.locked) so an expired user cannot come
    # back on the next unlock.
    case "$proto" in
        hysteria) _ldb=/etc/hysteria/users.db.locked ;;
        anytls)   _ldb=/etc/sing-box/users.db.locked ;;
        juicity)  _ldb=/etc/juicity/users.db.locked ;;
        mieru)    _ldb=/etc/mieru/users.db.locked ;;
        tuic)     _ldb=/etc/sing-box/tuic-users.db.locked ;;
        ikev2)    _ldb=/etc/ikev2/users.db.locked ;;
        *)        _ldb="" ;;
    esac
    [[ -n "$_ldb" && -f "$_ldb" ]] && sed -i "/^$user /d" "$_ldb" 2>/dev/null || true
    case "$proto" in
        vmess|vless|trojan|ssws|reality)
            # v2.52: the Xray removal is batched AFTER the loop — the
            # record is deleted only once that removal succeeds (see
            # the batch-apply block below). Deleting it here would
            # leave an expired user live in the config forever if
            # the apply failed, with no record left to re-trigger
            # the removal.
            _XRAY_DEFERRED="$_XRAY_DEFERRED $user"
            ;;
        *)
            user_delete_record "$user"
            rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
            removed=$((removed + 1))
            ;;
    esac
done

# ---------- batch apply (v2.48): one validate + one restart per service ----------
# v3 (AVP-004): the whole read-modify-write runs under the Xray
# lock via xray_edit_locked, so a concurrent add cannot be lost by
# this batch removal (or vice versa).
if [[ -n "${_XRAY_REMOVE:-}" ]]; then
    xray_backup
    # Build one jq program removing every collected user from its
    # protocol's inbounds (tags are per-user; duplicates are harmless).
    # Usernames are passed with --arg, never interpolated into the
    # program text.
    _jq_prog=""
    _jq_args=()
    _i=0
    for _u in $_XRAY_REMOVE; do
        _p=$(printf '%s' "$_XRAY_PROTOS" | awk '{print $1}'); _XRAY_PROTOS="${_XRAY_PROTOS#* }"
        _tags=$(printf '%s' "$(xray_tags_for "$_p")" | jq -R 'split(" ")')
        _i=$(( _i + 1 ))
        _jq_args+=(--arg "_u$_i" "$_u")
        _jq_prog="$_jq_prog | (.inbounds[] | select(.tag as \$t | $_tags | index(\$t)) | .settings.clients) |= map(select(.email != \$_u$_i))"
    done
    _jq_prog="${_jq_prog# | }"
    _XRAY_APPLIED=0
    if xray_edit_locked "$_jq_prog" "${_jq_args[@]}"; then
        _XRAY_APPLIED=1
    else
        echo "WARNING: could not build/apply the batched Xray config — expired Xray users were NOT removed from the config."
    fi
    # v2.52: delete the deferred Xray records only now that the
    # batched removal succeeded. On failure the records survive so
    # the next sweep retries the removal.
    if [[ "$_XRAY_APPLIED" == "1" ]]; then
        for _u in $_XRAY_DEFERRED; do
            user_delete_record "$_u"
            rm -f "/etc/vpn/usage/$_u.json" "$USERS_DIR/$_u.locked"
            removed=$((removed + 1))
        done
    else
        echo "WARNING: expired Xray users were NOT removed from the config — their records were kept so the next sweep retries."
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
if [[ -n "${_OVPN_EXPIRE:-}" ]]; then
    # v2.50: ovpn_revoke_batch (ovpn-lib.sh) owns the revoke + one
    # CRL rebuild + one restart — the old inlined copy drifted from
    # ovpn_revoke (no restart retry, no CRL/restart distinction).
    # Return codes: 0 ok, 1 revoke/CRL failed, 2 CRL installed but
    # the service did not restart.
    _ovpn_lib=""
    for _l in /etc/autoscriptvpn/openvpn/ovpn-lib.sh /root/AutoVPN-Pro/openvpn/ovpn-lib.sh ./openvpn/ovpn-lib.sh; do
        [[ -f "$_l" ]] && { _ovpn_lib="$_l"; break; }
    done
    if [[ -n "$_ovpn_lib" ]]; then
        # shellcheck disable=SC1090
        source "$_ovpn_lib"
        # shellcheck disable=SC2086
        ovpn_revoke_batch $_OVPN_EXPIRE
        _ovpn_rc=$?
        if [[ "$_ovpn_rc" == "2" ]]; then
            echo "Warning: OpenVPN certificates were revoked and the CRL rebuilt, but OpenVPN did not restart — revoked certs may still connect until it is restarted." >&2
        elif [[ "$_ovpn_rc" != "0" ]]; then
            echo "Warning: OpenVPN CRL rebuild failed after batch expiry removal — revoked certs may still connect until the CRL is rebuilt." >&2
        fi
    else
        echo "Warning: ovpn-lib.sh not found — expired OpenVPN users were NOT revoked (their certs stay valid)." >&2
    fi
fi

# ---------- OpenVPN CRL refresh (v3, AVP-125) ----------
# easy-rsa CRLs live 180 days; without a refresh, valid clients
# start being rejected once nextUpdate passes while OpenVPN still
# shows ONLINE. Runs on every sweep (cheap no-op when the CRL is
# fresh) and never fails the sweep over it.
if [[ -f /etc/openvpn/server/server.conf ]]; then
    _ovpn_lib=""
    for _l in /etc/autoscriptvpn/openvpn/ovpn-lib.sh /root/AutoVPN-Pro/openvpn/ovpn-lib.sh ./openvpn/ovpn-lib.sh; do
        [[ -f "$_l" ]] && { _ovpn_lib="$_l"; break; }
    done
    if [[ -n "$_ovpn_lib" ]]; then
        # shellcheck disable=SC1090
        source "$_ovpn_lib"
        ovpn_refresh_crl 2>/dev/null || echo "Warning: OpenVPN CRL refresh did not run — check the CRL expiry (openssl crl -in /etc/openvpn/server/crl.pem -noout -nextupdate)." >&2
    fi
fi

echo "Expired accounts removed: $removed"
exit 0
