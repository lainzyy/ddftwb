#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - uninstall.sh
#  FULL uninstall: removes everything the installer creates.
#  Works from the installed copy (/etc/autoscriptvpn/) and
#  from the repo (./uninstall.sh). Asks for confirmation
#  first. Run as root.
#
#  What it removes:
#   - services: xray, nginx site, dropbear, dropbear-ws,
#     stunnel-ws, ws-dropbear, ws-stunnel, udp-custom, udpgw,
#     wg-quick@wg0, zivpn, openvpn-server@server, slowdns,
#     haproxy, autovpn-webui, autovpn-telegram, hysteria-server,
#     hysteria1-server, sing-box, juicity-server, mita, strongswan-starter
#     (+ their units)
#   - binaries: xray, dropbearws, stunnelws, ws-*.py,
#     udp-custom, badvpn-udpgw, zivpn, dnstt-server, hysteria1
#   - configs: /etc/xray, /etc/v2ray, /etc/zivpn, /etc/wireguard,
#     /etc/udp-custom, /etc/slowdns, /etc/vpn, /etc/autoscriptvpn,
#     /etc/openvpn/server (our files only), /etc/haproxy config,
#     /etc/nginx/conf.d/xray.conf, /root/domain, /root/accounts
#   - menus: /usr/bin/menu, /usr/local/bin/vpn, m-*, tools-menu,
#     tool scripts in /usr/bin
#   - cron: /etc/cron.d/autovpn-*, /etc/cron.d/xray
#   - iptables: our VPNACCT chain, DNSTT 53 redirect, ZiVPN
#     6000:19999 redirect, OpenVPN/WireGuard NAT rules
#   - restores: the Nginx default site, a stock /root/.profile
#     (no auto-menu), and the default SSH banner
#  What it does NOT remove: the nginx/openvpn/wireguard packages
#  themselves (use apt remove if you want them gone), the system
#  users created for VPN accounts (they are listed at the end
#  so you can delete them), and /root/AutoVPN-Pro unless you
#  confirm (it is the source you ran this from).
# ==========================================================

RED='\033[1;38;5;203m'
GREEN='\033[0;38;5;48m'
YELLOW='\033[1;38;5;220m'
CYAN='\033[1;38;5;51m'
NC='\033[0m'

if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}[ERROR] Run this script as root!${NC}"
    exit 1
fi

info() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1"; }

# ---------- confirm ----------
read -rp "Are you sure you want to remove ALL AutoVPN-Pro services and files? [y/N]: " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Uninstall cancelled."; exit 1; }

for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
clear
theme_banner "UNINSTALL AUTOVPN-PRO"

# ---------- stop + disable services ----------
services=(
    autovpn-webui autovpn-telegram
    xray nginx haproxy
    dropbear dropbear-ws stunnel-ws ws-dropbear ws-stunnel
    udp-custom udpgw stunnel4
    wg-quick@wg0 zivpn
    openvpn-server@server slowdns slowdns2 dns-router slipstream
    hysteria-server hysteria1-server sing-box juicity-server mita strongswan-starter
)
for svc in "${services[@]}"; do
    if systemctl list-unit-files 2>/dev/null | grep -q "^${svc}"; then
        info "Stopping service: $svc"
        systemctl stop "$svc" >/dev/null 2>&1 || true
        systemctl disable "$svc" >/dev/null 2>&1 || true
    fi
done

# ---------- remove systemd units we created ----------
info "Removing systemd units..."
rm -f /etc/systemd/system/xray.service
rm -f /etc/systemd/system/dropbear.service
rm -f /etc/systemd/system/dropbear-ws.service
rm -f /etc/systemd/system/stunnel-ws.service
rm -f /etc/systemd/system/ws-dropbear.service
rm -f /etc/systemd/system/ws-stunnel.service
rm -f /etc/systemd/system/udp-custom.service
rm -f /etc/systemd/system/udpgw.service
rm -f /etc/systemd/system/zivpn.service
rm -f /etc/systemd/system/slowdns.service
rm -f /etc/systemd/system/slowdns2.service
rm -f /etc/systemd/system/dns-router.service
rm -f /etc/systemd/system/slipstream.service
rm -f /etc/systemd/system/autovpn-webui.service
rm -f /etc/systemd/system/autovpn-telegram.service
rm -f /etc/systemd/system/hysteria-server.service
rm -f /etc/systemd/system/hysteria1-server.service
rm -f /etc/systemd/system/sing-box.service
rm -f /etc/systemd/system/juicity-server.service
rm -f /etc/systemd/system/mita.service
rm -f /etc/systemd/system/strongswan-starter.service
rm -f /etc/systemd/system/acme*.service /etc/systemd/system/acme*.timer
systemctl daemon-reload 2>/dev/null || true
systemctl daemon-reexec 2>/dev/null || true
sleep 2

# ---------- remove binaries ----------
info "Removing binaries..."
rm -f /usr/local/bin/xray
rm -f /usr/local/bin/dropbearws /usr/local/bin/stunnelws
rm -f /usr/local/bin/ws-dropbear.py /usr/local/bin/ws-stunnel.py
rm -f /usr/local/bin/udp-custom /usr/local/bin/badvpn-udpgw
rm -f /usr/local/bin/zivpn /usr/local/bin/dnstt-server
rm -f /usr/local/bin/dns-router.py /usr/local/bin/slipstream-server
rm -f /usr/local/bin/hysteria /usr/local/bin/hysteria1 /usr/local/bin/sing-box /usr/local/bin/juicity-server
rm -f /usr/bin/mita /usr/local/bin/mita
rm -rf /etc/hysteria /etc/hysteria1 /etc/sing-box /etc/juicity /etc/mieru /etc/mita /var/lib/mita
rm -rf /etc/ikev2 /etc/ipsec.d
rm -f /etc/ipsec.conf /etc/ipsec.secrets /etc/strongswan.conf
rm -f /etc/vpn/dnstt2.key /etc/vpn/dnstt2.pub /etc/vpn/dnsboost.conf /etc/vpn/reality.conf
rm -rf /etc/vpn/slipstream /etc/vpn/slipstream.conf

# ---------- remove iptables rules we added ----------
info "Removing firewall rules..."
iptables -D OUTPUT -j VPNACCT 2>/dev/null || true
iptables -F VPNACCT 2>/dev/null || true
iptables -X VPNACCT 2>/dev/null || true
iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
iptables -t nat -D PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || true
iptables -t nat -D PREROUTING -p udp --dport 6000:19999 -m multiport ! --dports 8443,9443,16491:16493 -j REDIRECT --to-ports 5667 2>/dev/null || true
rm -f /usr/local/sbin/autovpn-udp-gate
iptables -t nat -D POSTROUTING -s 10.8.0.0/24 -j MASQUERADE 2>/dev/null || true
iptables -t nat -D POSTROUTING -s 10.66.66.0/24 -j MASQUERADE 2>/dev/null || true
# v2.47: remove the leftover PREROUTING ACCEPT rules the installers
# added to protect protocol ports from the udp-custom catch-all DNAT
# (Hysteria 443, IKEv2 500/4500, Juicity 8443, mKCP 16491/16492,
# XHTTP 16493, OpenVPN 1194, TUIC 9443, WireGuard 51820, ZiVPN 5667).
for _p in 443 500 4500 8443 16491 16492 16493 1194 2005 5300 7300 36712 9443 51820 5667; do
    iptables -t nat -D PREROUTING -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
done
# WireGuard/OpenVPN/IKEv2 MASQUERADE rules added with a specific interface:
iptables -t nat -S POSTROUTING 2>/dev/null | grep -E '10\.(8|66|10)\.' | while read -r _ _ rule; do
    iptables -t nat -D POSTROUTING $rule 2>/dev/null || true
done
# v2.52: WireGuard's PostUp adds `-o <iface> -j MASQUERADE` with NO
# `-s` subnet, so the grep above misses it. Delete every POSTROUTING
# MASQUERADE rule that has no source subnet (a MASQUERADE without
# -s on a plain server is the WireGuard rule — Docker and the other
# protocols all use -s and are untouched).
iptables -t nat -S POSTROUTING 2>/dev/null | grep -F ' -j MASQUERADE' | grep -v ' -s ' | while read -r _ _ rule; do
    iptables -t nat -D POSTROUTING $rule 2>/dev/null || true
done
# v2.52: WireGuard's PostUp FORWARD rules (-i wg0 / -o wg0 ACCEPT)
# are not removed by the MASQUERADE cleanup above either.
iptables -D FORWARD -i wg0 -j ACCEPT 2>/dev/null || true
iptables -D FORWARD -o wg0 -j ACCEPT 2>/dev/null || true
# IKEv2 MASQUERADE + mangle (TCPMSS) rules for the 10.10.10.0/24 pool,
# and the IKEv2 ESP FORWARD rules — by exact match, any interface.
for _iface in eth0 ens3; do
    iptables -t nat -D POSTROUTING -s 10.10.10.0/24 -o "$_iface" -j MASQUERADE 2>/dev/null || true
    iptables -t mangle -D FORWARD --match policy --pol ipsec --dir in \
        -s 10.10.10.0/24 -o "$_iface" -p tcp -m tcp --tcp-flags SYN,RST SYN \
        -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360 2>/dev/null || true
done
iptables -D FORWARD --match policy --pol ipsec --dir in --proto esp -s 10.10.10.0/24 -j ACCEPT 2>/dev/null || true
iptables -D FORWARD --match policy --pol ipsec --dir out --proto esp -d 10.10.10.0/24 -j ACCEPT 2>/dev/null || true
# Torrent block rules (tagged with the autovpn-torrent-block comment
# by tools/torrent.sh): delete every rule carrying that marker.
for _chain in FORWARD OUTPUT; do
    iptables -S "$_chain" 2>/dev/null | grep -F 'autovpn-torrent-block' | while read -r _a _rule; do
        iptables -D "$_chain" $_rule 2>/dev/null || true
    done
done
netfilter-persistent save >/dev/null 2>&1 || true

# ---------- remove configs ----------
info "Removing configurations..."
# acme.sh — only if installed by this project (v2.47): install/xray.sh
# leaves /etc/vpn/acme-project-installed as the marker. A pre-existing
# user acme.sh (no marker) is left alone. Checked here, before
# /etc/vpn is removed below.
if [[ -f /etc/vpn/acme-project-installed ]]; then
    rm -rf ~/.acme.sh
fi
rm -rf /etc/xray /etc/v2ray /etc/zivpn /etc/wireguard /etc/udp-custom /etc/slowdns
rm -rf /etc/vpn /etc/autoscriptvpn
# v2.52: the Let's Encrypt cert mirror (install/xray.sh copies
# /etc/xray/cert.crt + private.key here for stunnel/sing-box) was
# left behind — remove it with the rest of the configs.
rm -f /etc/ssl/certs/vpn.crt /etc/ssl/private/vpn.key
rm -f /etc/nginx/conf.d/xray.conf
rm -f /etc/default/dropbear
rm -f /etc/profile.d/vpn-limit.sh /etc/profile.d/no-login.sh
rm -f /root/domain /root/scdomain /root/log-install.txt
rm -f /etc/log-create-ssh.log
rm -rf /root/accounts /root/backup-autovpn-pro /root/backup-autovpn-pro.zip /root/backup-autovpn-pro.tar.gz
rm -f /etc/sysctl.d/30-wg.conf /etc/sysctl.d/30-openvpn.conf
# OpenVPN: only the files this project created.
rm -f /etc/openvpn/server/server.conf /etc/openvpn/server/ca.crt \
      /etc/openvpn/server/server.crt /etc/openvpn/server/server.key \
      /etc/openvpn/server/dh.pem /etc/openvpn/server/ta.key \
      /etc/openvpn/server/ipp.txt /etc/openvpn/server/openvpn-status.log
rm -rf /etc/openvpn/easy-rsa /etc/openvpn/client-template
rm -f /var/log/openvpn.log
# HAProxy: remove only our generated config, keep the package.
rm -f /etc/haproxy/haproxy.cfg
# Stunnel config + defaults (v2.47).
rm -f /etc/stunnel/stunnel.conf /etc/default/stunnel4

# ---------- restore Nginx default site + SSH banner ----------
info "Restoring defaults..."
if [[ ! -f /etc/nginx/sites-enabled/default ]]; then
    cat > /etc/nginx/sites-available/default <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    root /var/www/html;
    index index.html index.htm;
    server_name _;
    location / {
        try_files $uri $uri/ =404;
    }
}
EOF
    ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default 2>/dev/null || true
fi
printf 'Welcome to this server.\n' > /etc/issue.net
chmod 644 /etc/issue.net

# ---------- remove menus ----------
info "Removing menu commands..."
for bin in menu vpn m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn \
           m-openvpn m-hysteria m-hysteria1 m-anytls m-juicity m-mieru m-tuic \
           m-ikev2 m-dnsboost m-reality m-slipstream \
           tools-menu backup.sh speedtest.sh domain.sh running.sh \
           list-users.sh online.sh usage.sh; do
    rm -f "/usr/bin/$bin" "/usr/local/bin/$bin"
done

# ---------- remove cron jobs ----------
info "Cleaning cron jobs..."
rm -f /etc/cron.d/autovpn-expire /etc/cron.d/autovpn-limits /etc/cron.d/autovpn-usage /etc/cron.d/autovpn-notify
rm -f /etc/cron.d/autovpn-*
rm -f /etc/cron.d/xray /etc/cron.d/autoscript
systemctl restart cron 2>/dev/null || true

# ---------- remove trial users + list remaining VPN users ----------
info "Removing trial users..."
awk -F: '/^trial/ {print $1}' /etc/passwd 2>/dev/null | while read -r user; do
    userdel -f "$user" >/dev/null 2>&1 || true
done

# ---------- restore /root/.profile (no auto-menu) ----------
# v2.48: only strip the AutoVPN-Pro auto-menu lines — the old version
# overwrote the whole file and destroyed the user's own .profile.
if [[ -f /root/.profile ]]; then
    cp -f /root/.profile "/root/.profile.autovpn-backup-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    grep -v -e '^clear$' -e '^menu$' /root/.profile > /root/.profile.tmp 2>/dev/null && mv /root/.profile.tmp /root/.profile
    chmod 644 /root/.profile
fi

# ---------- clean temp ----------
rm -rf /tmp/xray /tmp/badvpn /tmp/dnstt
rm -f /tmp/xray.zip

# ---------- remove source (only with a second confirmation) ----------
if [[ -d /root/AutoVPN-Pro ]]; then
    read -rp "Also delete the source folder /root/AutoVPN-Pro? [y/N]: " del_src
    if [[ "$del_src" =~ ^[Yy]$ ]]; then
        rm -rf /root/AutoVPN-Pro
        info "Source folder removed."
    fi
fi

# ---------- finish ----------
clear
theme_banner "AUTOVPN-PRO REMOVED"
echo ""
echo -e " NGINX site    : REMOVED"
echo -e " XRAY          : REMOVED"
echo -e " SSH WS        : REMOVED"
echo -e " WireGuard     : REMOVED"
echo -e " OpenVPN       : REMOVED"
echo -e " SlowDNS       : REMOVED"
echo -e " HAProxy       : REMOVED"
echo -e " UDP Custom    : REMOVED"
echo -e " UDPGW         : REMOVED"
echo -e " UDP ZiVPN     : REMOVED"
echo -e " Web UI        : REMOVED"
echo -e " Telegram Bot  : REMOVED"
echo ""
echo -e "${YELLOW}Note:${NC} VPN system user accounts were NOT deleted automatically"
echo "(only their records in /etc/vpn/users were removed)."
echo "Check /etc/passwd for the accounts you created, then delete"
echo "each one with:  userdel -f <username>"
echo ""
echo -e "${YELLOW}Recommended reboot:${NC} reboot"
echo ""
