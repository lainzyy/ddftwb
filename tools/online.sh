#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  ddftwb - tools/online.sh
#  Real online users per protocol (see lib.sh for the method).
#  SSH: live sshd sessions (who). Xray: distinct emails with
#  traffic in the last 15 minutes (access log). WireGuard:
#  handshakes in the last 180 seconds. OpenVPN: CLIENT_LIST
#  rows in the status file. ZiVPN / UDP Custom / BadVPN /
#  SlowDNS have no per-user session data and show "—".
# ==========================================================
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/ddftwb/lib.sh /root/ddftwb/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "ONLINE USERS"
echo ""

echo "SSH — live sessions (who):"
online=$(ssh_online_users)
if [[ -z "$online" ]]; then echo "  (none)"; else
    while read -r u; do
        printf '  %-18s %s session(s)\n' "$u" "$(ssh_session_count "$u")"
    done <<<"$online"
fi
echo "  Total SSH online: $(online_count ssh)"
echo ""

echo "Xray — traffic in the last 15 minutes (access log):"
online=$(xray_online_users 15)
if [[ -z "$online" ]]; then echo "  (none)"; else
    while IFS='|' read -r email ip; do
        printf '  %-18s %s\n' "$email" "$ip"
    done <<<"$online"
fi
echo "  Total Xray online: $(online_count xray)"
echo ""

echo "WireGuard — handshake in the last 3 minutes:"
online=$(wg_online_users)
if [[ -z "$online" ]]; then echo "  (none)"; else printf '  %s\n' "$online"; fi
echo "  Total WireGuard online: $(online_count wireguard)"
echo ""

echo "OpenVPN — connected clients (status file):"
online=$(openvpn_online_users)
if [[ -z "$online" ]]; then echo "  (none)"; else printf '  %s\n' "$online"; fi
echo "  Total OpenVPN online: $(online_count openvpn)"
echo ""

echo "ZiVPN / UDP Custom / BadVPN / SlowDNS: — (no per-user session data)"
echo ""
echo "TOTAL ONLINE: $(total_online)"
echo ""
pause
exec menu
