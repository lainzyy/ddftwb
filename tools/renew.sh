#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - tools/renew.sh — renew any user by days.
# Usage: renew.sh <protocol> <username> <days>
# Protocol: vmess|vless|trojan|ssws|reality|ssh|zivpn|wireguard|hysteria|hysteria1|anytls|juicity|mieru|tuic|ikev2|openvpn
# Rule: new expiry = current expiry + days; if already expired
# or unlimited, new expiry = today + days.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

proto="${1:-}"
user="${2:-}"
days="${3:-}"
# Sing-box account changes share the CLI/bot transaction and lock.
if [[ "$proto" == anytls || "$proto" == tuic ]]; then
    _manager="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/singbox-users.sh"
    [[ -f "$_manager" ]] || {
        echo "ERROR: singbox-users.sh is missing." >&2
        exit 1
    }
    exec bash "$_manager" renew "$proto" "$user" "$days"
fi

[[ -n "$proto" && -n "$user" && "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] ||
    {
        echo "Usage: renew.sh <protocol> <username> <days>"
        exit 1
    }

old_exp=$(user_field "$user" expiry)
if [[ -z "$old_exp" || "$old_exp" == "unlimited" ]]; then
    base=$(date +%F)
elif date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
    base="$old_exp"
else
    base=$(date +%F)
fi
new_exp=$(date -d "$base + $days days" +%Y-%m-%d)

case "$proto" in
    ssh)
        chage -E "$new_exp" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null ||
            {
                echo "Failed to update the account expiry."
                exit 1
            }
        ;;
    zivpn)
        # A GB-locked user's line lives in users.db.locked, not
        # users.db — renewing only users.db silently did nothing
        # for locked users (same fix as udp/renew-zivpn.sh).
        for _dbf in /etc/zivpn/users.db /etc/zivpn/users.db.locked; do
            [[ -f "$_dbf" ]] || continue
            sed -i "s/^$user .*/$user $new_exp/" "$_dbf" 2>/dev/null || true
        done
        ;;
    openvpn)
        # v2.50: renew-openvpn.sh (argv mode) owns the expiry math
        # for OpenVPN — the client certificate is long-lived and is
        # NOT re-issued, only the record expiry changes, so this
        # exits after the delegate runs (the shared code below would
        # update the record a second time). Falls back to the
        # record-only update below when the script is missing (old
        # install without openvpn/renew-openvpn.sh).
        _ovpn_renew=""
        for _r in /etc/autoscriptvpn/openvpn/renew-openvpn.sh ./openvpn/renew-openvpn.sh; do
            [[ -f "$_r" ]] && {
                _ovpn_renew="$_r"
                break
            }
        done
        if [[ -n "$_ovpn_renew" ]]; then
            bash "$_ovpn_renew" "$user" "$days" || exit 1
            exit 0
        fi
        : # expiry lives in the record only for OpenVPN
        ;;
    vmess | vless | trojan | ssws | reality | wireguard | hysteria | hysteria1 | juicity | mieru | ikev2)
        # Expiry lives in the record only for these protocols (v2.47).
        # For the .db protocols the users.db expiry line is updated by
        # that protocol's own renew-*.sh; this tool updates the record.
        # v2.49: also sync the new expiry into the protocol's users.db
        # line (and users.db.locked, for a GB-locked user) so a
        # panel/bot renew does not leave a stale expiry behind in the
        # database. No config rebuild: expiry is not a daemon input
        # (it is enforced by expire-accounts.sh from the record).
        case "$proto" in
            hysteria) _rdb=/etc/hysteria/users.db ;;
            hysteria1) _rdb=/etc/hysteria1/users.db ;;
            juicity) _rdb=/etc/juicity/users.db ;;
            mieru) _rdb=/etc/mieru/users.db ;;
            ikev2) _rdb=/etc/ikev2/users.db ;;
            *) _rdb="" ;;
        esac
        if [[ -n "$_rdb" ]]; then
            for _rf in "$_rdb" "${_rdb}.locked"; do
                [[ -f "$_rf" ]] || continue
                # Replace only the expiry field (last field); the
                # password/uuid fields are preserved untouched.
                if ! awk -v u="$user" -v e="$new_exp" '$1 == u { $NF = e } { print }' "$_rf" >"${_rf}.tmp" 2>/dev/null ||
                    ! mv "${_rf}.tmp" "$_rf" 2>/dev/null; then
                    rm -f "${_rf}.tmp"
                fi
            done
        fi
        : # expiry lives in the record only for these protocols
        ;;
    *)
        echo "Unknown protocol: $proto"
        exit 1
        ;;
esac

uuid=$(user_field "$user" uuid)
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
user_record "$user" "$proto" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}"
echo "Renewed: $user ($old_exp -> $new_exp)."
