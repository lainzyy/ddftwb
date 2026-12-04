#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/running.sh — active services status.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

clear
theme_banner "ACTIVE SERVICES STATUS"
echo ""
services=(
  "ssh" "dropbear" "dropbear-ws" "stunnel-ws" "ws-dropbear" "ws-stunnel"
  "xray" "nginx" "stunnel4" "wg-quick@wg0" "zivpn" "udp-custom" "udpgw"
  "openvpn-server@server" "slowdns" "slowdns2" "dns-router" "haproxy" "autovpn-webui" "autovpn-telegram"
  "hysteria-server" "sing-box" "juicity-server" "mita" "slipstream" "strongswan-starter"
)
for svc in "${services[@]}"; do
    status=$(systemctl is-active "$svc" 2>/dev/null || echo "not-installed")
    printf "%-24s : %s\n" "$svc" "$status"
done
echo ""
pause
exec menu
