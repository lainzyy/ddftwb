#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - tools/running.sh — active services status.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

clear
theme_banner "ACTIVE SERVICES STATUS"
echo ""
services=(
    "ssh" "dropbear" "dropbear-ws" "stunnel-ws"
    "xray" "nginx" "stunnel4" "wg-quick@wg0" "zivpn" "udp-custom" "udpgw"
    "openvpn-server@server" "slowdns" "slowdns2" "slowdns-xray" "dns-router" "haproxy" "autovpn-webui" "autovpn-telegram"
    "hysteria-server" "sing-box" "juicity-server" "mita" "slipstream" "strongswan-starter"
    "hysteria1-server"
)
for svc in "${services[@]}"; do
    status=$(systemctl is-active "$svc" 2>/dev/null || echo "not-installed")
    printf "%-24s : %s\n" "$svc" "$status"
done
echo ""
pause
exec menu
