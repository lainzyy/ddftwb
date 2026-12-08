#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/list-openvpn.sh
#  Lists OpenVPN users from their records in
#  /etc/vpn/users/*.json (protocol openvpn), cross-checked
#  against the client certificates in the easy-rsa PKI so
#  orphaned certificates and broken records are visible.
#  Telegram: @PacketBreaker
# ==========================================================
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh ../theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/openvpn ]] && DIR=/etc/autoscriptvpn/openvpn
# shellcheck disable=SC1091
source "$DIR/ovpn-lib.sh"

if ! ovpn_installed; then
    theme_err "OpenVPN is not installed (or its PKI is missing):"
    ovpn_pki_status
    exit 1
fi

echo "OpenVPN Accounts:"
echo "----------------------------------------"
mapfile -t users < <(list_users openvpn)
if [[ ${#users[@]} -eq 0 ]]; then
    echo "  (none)"
else
    printf '  %-24s %-12s %s\n' "USER" "EXPIRY" "STATUS"
    while IFS='|' read -r u exp _uuid; do
        [[ -n "$u" ]] || continue
        status="ok"
        ovpn_cert_exists "$u" || status="NO CERT — delete and re-add"
        [[ -f "$OVPN_ACCOUNTS_DIR/$u.ovpn" ]] || status="$status / NO .ovpn FILE"
        if openvpn_online_users 2>/dev/null | grep -qx "$u"; then
            status="$status / ONLINE"
        fi
        printf '  %-24s %-12s %s\n' "$u" "${exp:-unlimited}" "$status"
    done <<<"$(printf '%s\n' "${users[@]}")"
fi
echo "----------------------------------------"
echo ""

# PKI cross-check: client certificates with no user record are
# orphaned (they can still connect) — delete them with
# del-openvpn.sh or add a record for the name.
orphans=()
if [[ -d "$OVPN_PKI/issued" ]]; then
    while IFS= read -r crt; do
        [[ -n "$crt" ]] || continue
        [[ "$crt" == "server" ]] && continue
        [[ -f "$USERS_DIR/$crt.json" ]] && continue
        orphans+=("$crt")
    done < <(find "$OVPN_PKI/issued" -maxdepth 1 -type f -name '*.crt' -printf '%f\n' 2>/dev/null |
        sed 's/\.crt$//' | sort -u)
fi
if [[ ${#orphans[@]} -gt 0 ]]; then
    echo "Certificates in the PKI with NO user record (orphaned — can still connect):"
    printf '  %s\n' "${orphans[@]}"
    echo ""
fi

online=$(openvpn_online_users 2>/dev/null)
online_count=0
[[ -n "$online" ]] && online_count=$(printf '%s\n' "$online" | wc -l)
echo "Online now: $online_count"
[[ -n "$online" ]] && printf '  %s\n' "$online"
echo ""
pause
exec m-openvpn
