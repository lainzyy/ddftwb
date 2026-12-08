#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/expire-accounts.sh
#  Removes expired accounts. Usage:
#    expire-accounts.sh           (all protocols)
#    expire-accounts.sh ssh       (SSH only)
#    expire-accounts.sh xray      (Xray only)
#    expire-accounts.sh zivpn     (ZiVPN only)
#    expire-accounts.sh singbox   (AnyTLS + TUIC only)
#  Rule: expiry is taken from the user record in
#  /etc/vpn/users/<user>.json. "unlimited" never expires.
#  SSH: sessions killed, system user removed, record removed.
#  Xray: client removed from every inbound, record removed.
#  ZiVPN: line removed from users.db, config rebuilt.
# ==========================================================
set -u
SCOPE="${1:-all}"
case "$SCOPE" in
    all | ssh | xray | zivpn | singbox) ;;
    *)
        echo "Unknown scope: '$SCOPE' (expected: all, ssh, xray, zivpn, singbox)." >&2
        exit 1
        ;;
esac
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Recheck sing-box expiry under the account lock; renewal cannot race this
# sweep. A failed apply retains records and databases for the next run.
if [[ "$SCOPE" == all || "$SCOPE" == singbox ]]; then
    _manager="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/singbox-users.sh"
    _sb_result=0
    if [[ -f "$_manager" ]]; then
        bash "$_manager" expire || _sb_result=$?
    else
        echo "WARNING: singbox-users.sh is missing; sing-box account expiry was skipped." >&2
        _sb_result=1
    fi
    [[ "$SCOPE" == singbox ]] && exit "$_sb_result"
fi

now=$(date +%s)
removed=0
# v2.52: batch collectors MUST be initialised here — under `set -u`
# the first append ("${_XRAY_REMOVE} $user") aborts the whole script
# (same latent bug check-limits.sh fixed for its own batches).
_XRAY_REMOVE=""
_XRAY_DEFERRED=""
_EXPIRY_FAILED=0
declare -A _DB_EXPIRE=()

for rec in "$USERS_DIR"/*.json; do
    [[ -f "$rec" ]] || continue
    user=$(basename "$rec" .json)
    valid_username "$user" || {
        echo "WARNING: invalid account filename: $rec" >&2
        _EXPIRY_FAILED=1
        continue
    }
    proto=$(user_field "$user" protocol)
    # The shared transaction above owns sing-box expiry and retry handling.
    [[ "$proto" == anytls || "$proto" == tuic ]] && continue
    exp=$(user_field "$user" expiry)
    [[ -z "$exp" || "$exp" == "unlimited" ]] && continue
    date -d "$exp" +%s >/dev/null 2>&1 || continue
    # v2.48: expiry is a date, not a timestamp — the account lives
    # until the END of its expiry day (23:59:59), not from 00:00.
    (($(date -d "$exp 23:59:59" +%s) >= now)) && continue

    case "$SCOPE" in
        ssh) [[ "$proto" == "ssh" ]] || continue ;;
        xray) [[ "$proto" =~ ^(vmess|vless|trojan|ssws|reality)$ ]] || continue ;;
        zivpn) [[ "$proto" == "zivpn" ]] || continue ;;
    esac

    case "$proto" in
        ssh)
            _uid=$(id -u "$user" 2>/dev/null || true)
            pkill -u "$user" 2>/dev/null || true
            userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
            if id "$user" >/dev/null 2>&1; then
                echo "WARNING: SSH deletion failed for $user; metadata was retained." >&2
                _EXPIRY_FAILED=1
                continue
            fi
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
        vmess | vless | trojan | ssws | reality)
            # v2.48: batch — collect, apply once after the loop.
            _XRAY_REMOVE="${_XRAY_REMOVE} $user|$proto"
            echo "Expired: removing $proto user $user (expired $exp)."
            ;;
        zivpn | hysteria | hysteria1 | juicity | mieru | ikev2)
            _DB_EXPIRE[$proto]="${_DB_EXPIRE[$proto]:-} $user"
            continue
            ;;
        wireguard)
            _WG_EXPIRE="${_WG_EXPIRE:-} $user"
            continue
            ;;
        openvpn)
            # v2.49: batch — collect, revoke + one CRL rebuild after the
            # loop (per-user ovpn_revoke would restart OpenVPN once per
            # expired user). Keep bundles and metadata until CRL publication
            # and service startup succeed.
            _OVPN_EXPIRE="${_OVPN_EXPIRE:-} $user"
            continue
            ;;
        *)
            echo "WARNING: unsupported expiry protocol: $proto; metadata retained." >&2
            _EXPIRY_FAILED=1
            continue
            ;;
    esac
    case "$proto" in
        vmess | vless | trojan | ssws | reality)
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
if [[ -n "${_XRAY_REMOVE:-}" ]]; then
    xray_backup
    tmp=$(mktemp --suffix=.json)
    # Build one jq program removing every collected user from its
    # protocol's inbounds (tags are per-user; duplicates are harmless).
    # Usernames are passed with --arg, never interpolated into the
    # program text.
    _jq_prog=""
    _jq_args=()
    _i=0
    for _entry in $_XRAY_REMOVE; do
        _u="${_entry%%|*}"
        _p="${_entry#*|}"
        _tags=$(printf '%s' "$(xray_tags_for "$_p")" | jq -R 'split(" ")')
        _i=$((_i + 1))
        _jq_args+=(--arg "_u$_i" "$_u")
        _jq_prog="$_jq_prog | (.inbounds[] | select(.tag as \$t | $_tags | index(\$t)) | .settings.clients) |= map(select(.email != \$_u$_i))"
    done
    _jq_prog="${_jq_prog# | }"
    _XRAY_APPLIED=0
    if jq "${_jq_args[@]}" "$_jq_prog" "$XRAY_CONFIG" >"$tmp" 2>/dev/null; then
        if xray_apply "$tmp"; then
            _XRAY_APPLIED=1
        else
            echo "WARNING: Xray config apply failed after batch expiry removal."
        fi
    else
        rm -f "$tmp"
        echo "WARNING: could not build the batched Xray config — expired Xray users were NOT removed from the config."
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
        _EXPIRY_FAILED=1
        echo "WARNING: expired Xray users were NOT removed from the config — their records were kept so the next sweep retries."
    fi
fi
for _rb in zivpn hysteria hysteria1 juicity mieru ikev2; do
    [[ -n "${_DB_EXPIRE[$_rb]:-}" ]] || continue
    read -r -a _expired_users <<<"${_DB_EXPIRE[$_rb]}"
    if db_remove_users "$_rb" "${_expired_users[@]}"; then
        for _u in "${_expired_users[@]}"; do
            user_delete_record "$_u"
            rm -f "/etc/vpn/usage/$_u.json" "$USERS_DIR/$_u.locked"
            removed=$((removed + 1))
        done
    else
        _EXPIRY_FAILED=1
    fi
done
if [[ -n "${_WG_EXPIRE:-}" ]]; then
    read -r -a _expired_peers <<<"$_WG_EXPIRE"
    if wg_remove_peers "${_expired_peers[@]}"; then
        for _u in "${_expired_peers[@]}"; do
            user_delete_record "$_u"
            rm -f "/etc/wireguard/clients/$_u.conf" "/etc/wireguard/clients/$_u.png" \
                "/etc/vpn/usage/$_u.json" "$USERS_DIR/$_u.locked"
            removed=$((removed + 1))
        done
    else
        _EXPIRY_FAILED=1
    fi
fi
if [[ -n "${_OVPN_EXPIRE:-}" ]]; then
    # v2.50: ovpn_revoke_batch (ovpn-lib.sh) owns the revoke + one
    # CRL rebuild + one restart — the old inlined copy drifted from
    # ovpn_revoke (no restart retry, no CRL/restart distinction).
    # Return codes: 0 ok, 1 revoke/CRL failed, 2 CRL installed but
    # the service did not restart.
    _ovpn_lib=""
    for _l in /etc/autoscriptvpn/openvpn/ovpn-lib.sh /root/AutoVPN-Pro/openvpn/ovpn-lib.sh ./openvpn/ovpn-lib.sh; do
        [[ -f "$_l" ]] && {
            _ovpn_lib="$_l"
            break
        }
    done
    _ovpn_rc=1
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
    if [[ "$_ovpn_rc" == 0 ]]; then
        for _u in $_OVPN_EXPIRE; do
            user_delete_record "$_u"
            rm -f "/root/accounts/$_u.ovpn" "/etc/vpn/usage/$_u.json" "$USERS_DIR/$_u.locked"
            removed=$((removed + 1))
        done
    else
        _EXPIRY_FAILED=1
    fi
fi

echo "Expired accounts removed: $removed"
# Preserve a sing-box failure even when other protocol cleanup succeeded.
((_EXPIRY_FAILED == 0)) || exit 1
exit "${_sb_result:-0}"
