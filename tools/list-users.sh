#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/list-users.sh
#  Lists users of one protocol. Usage:
#    list-users.sh vmess|vless|trojan|ssws|ssh|wireguard|zivpn
#    list-users.sh --raw vmess   (machine-readable "N|user|expiry")
#  Output is ONE line per real user: a user present in several
#  inbounds (TLS / non-TLS / gRPC) is listed once.
# ==========================================================
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

RAW=0
[[ "$1" == "--raw" ]] && {
    RAW=1
    shift
}
PROTO="${1:-}"
if [[ -z "$PROTO" ]]; then
    echo "Usage: list-users.sh [--raw] vmess|vless|trojan|ssws|ssh|wireguard|zivpn"
    exit 1
fi

if [[ "$RAW" == "1" ]]; then
    i=1
    while IFS='|' read -r u exp _uuid; do
        [[ -n "$u" ]] || continue
        printf '%s|%s|%s\n' "$i" "$u" "${exp:-unlimited}"
        ((i++))
    done < <(list_users "$PROTO")
    exit 0
fi

printf ' %-4s %-20s %-14s %-10s %-10s\n' "NO" "USERNAME" "EXPIRES" "DATA GB" "MAX CONN"
echo "------------------------------------------------------------"
i=1
while IFS='|' read -r u exp _uuid; do
    [[ -n "$u" ]] || continue
    gb=$(user_field "$u" data_limit_gb)
    conn=$(user_field "$u" conn_limit)
    printf ' %-4s %-20s %-14s %-10s %-10s\n' "$i" "$u" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}"
    ((i++))
done < <(list_users "$PROTO")
echo "------------------------------------------------------------"
echo "Total $PROTO users: $((i - 1))"
