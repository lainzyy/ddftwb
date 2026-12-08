#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - wg/wg-show.sh — list WireGuard accounts + live status.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

echo "WireGuard Accounts:"
echo "----------------------------------------"
wg show wg0 2>/dev/null || echo "WireGuard is not running."
echo "----------------------------------------"
echo ""
echo "Online now (handshake in the last 3 minutes):"
online=$(wg_online_users)
[[ -z "$online" ]] && echo "  (none)" || printf '  %s\n' "$online"
echo ""
pause
exec m-wg
