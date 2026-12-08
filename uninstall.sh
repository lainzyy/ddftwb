#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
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
#   - restores: the Nginx default site, the marked /root/.profile menu block
#     (retaining other settings), and the default SSH banner
#  What it does NOT remove: the nginx/openvpn/wireguard packages
#  themselves (use apt remove if you want them gone), the system
#  users created for VPN accounts (they are listed at the end
#  so you can delete them), and /root/AutoVPN-Pro unless you
#  confirm (it is the source you ran this from).
# ==========================================================

RED='\033[1;38;5;203m'
GREEN='\033[0;38;5;48m'
YELLOW='\033[1;38;5;220m'
NC='\033[0m'

if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}[ERROR] Run this script as root!${NC}"
    exit 1
fi

info() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err() { echo -e "${RED}[ERROR]${NC} $1"; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SELF_DIR/install/transaction.sh" ]]; then
    source "$SELF_DIR/install/transaction.sh"
elif [[ -f /etc/autoscriptvpn/install/transaction.sh ]]; then
    source /etc/autoscriptvpn/install/transaction.sh
else
    err "Installer lock helper is missing; update the scripts before uninstalling."
    exit 1
fi
installer_lock || exit 1

# ---------- confirm ----------
read -rp "Are you sure you want to remove ALL AutoVPN-Pro services and files? [y/N]: " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || {
    echo "Uninstall cancelled."
    exit 1
}

for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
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
    openvpn-server@server slowdns slowdns2 slowdns-xray dns-router slipstream
    hysteria-server hysteria1-server sing-box juicity-server mita mita-start strongswan-starter
)
for svc in "${services[@]}"; do
    if systemctl cat "$svc" >/dev/null 2>&1 || systemctl is-active --quiet "$svc" 2>/dev/null; then
        info "Stopping service: $svc"
        systemctl stop "$svc" >/dev/null 2>&1 || true
        if systemctl is-active --quiet "$svc"; then
            err "Cannot stop $svc; refusing to remove files from a running service."
            exit 1
        fi
        systemctl disable "$svc" >/dev/null 2>&1 || true
    fi
done

# ---------- remove iptables rules we added ----------
info "Removing firewall rules..."
python3 "$SELF_DIR/tools/firewall-cleanup.py" || {
    err "Firewall cleanup failed; configurations were retained for recovery."
    exit 1
}
# Legacy unscoped MASQUERADE rules cannot be attributed safely. wg-quick
# normally removes its own PostDown rules; retain ambiguous leftovers.
netfilter-persistent save >/dev/null 2>&1 || warn "Could not persist firewall cleanup."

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
rm -f /etc/systemd/system/slowdns-xray.service
rm -f /etc/systemd/system/dns-router.service
rm -f /etc/systemd/system/slipstream.service
rm -f /etc/systemd/system/autovpn-webui.service
rm -f /etc/systemd/system/autovpn-telegram.service
rm -f /etc/systemd/system/hysteria-server.service
rm -f /etc/systemd/system/hysteria1-server.service
rm -f /etc/systemd/system/sing-box.service
rm -f /etc/systemd/system/juicity-server.service
rm -f /etc/systemd/system/mita.service /etc/systemd/system/mita-start.service
rm -f /etc/systemd/system/mita.service.d/autovpn-start.conf
rm -f /usr/local/sbin/autovpn-mieru-start /usr/local/sbin/autovpn-udp-gate
rm -f /etc/systemd/system/strongswan-starter.service
if [[ -f /etc/vpn/acme-project-installed ]]; then
    rm -f /etc/systemd/system/acme*.service /etc/systemd/system/acme*.timer
fi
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
rm -f /etc/vpn/dnstt-xray.key /etc/vpn/dnstt-xray.pub /etc/vpn/slowdns-xray.conf
rm -rf /etc/vpn/slipstream /etc/vpn/slipstream.conf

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
rm -f /etc/ssl/certs/vpn.crt /etc/ssl/private/vpn.key /etc/ssl/private/stunnel.pem
rm -f /etc/nginx/conf.d/xray.conf
# Remove only this project's placeholder default; restore an unrelated saved one.
for _site in /etc/nginx/conf.d/default.conf /etc/nginx/conf.d/default.conf.disabled; do
    if [[ -f "$_site" ]] && grep -qF '2026//ddftwb' "$_site"; then rm -f "$_site"; fi
done
if [[ -f /etc/nginx/conf.d/default.conf.disabled && ! -e /etc/nginx/conf.d/default.conf ]]; then
    mv /etc/nginx/conf.d/default.conf.disabled /etc/nginx/conf.d/default.conf || exit 1
fi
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
rm -f /etc/haproxy/vpn.pem /etc/haproxy/backend-ca.pem
# Stunnel config + defaults (v2.47).
rm -f /etc/stunnel/stunnel.conf /etc/default/stunnel4

# ---------- restore Nginx default site + SSH banner ----------
info "Restoring defaults..."
if [[ -d /etc/nginx/sites-available && -d /etc/nginx/sites-enabled && ! -e /etc/nginx/sites-enabled/default && ! -e /etc/nginx/conf.d/default.conf ]]; then
    if [[ ! -f /etc/nginx/sites-available/default ]]; then
        cat >/etc/nginx/sites-available/default <<'EOF'
# 2026//ddftwb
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
    fi
    ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default 2>/dev/null || true
fi
printf 'Welcome to this server.\n' >/etc/issue.net
chmod 644 /etc/issue.net

# ---------- remove menus ----------
info "Removing menu commands..."
for bin in menu vpn m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn \
    m-openvpn m-hysteria m-hysteria1 m-anytls m-juicity m-mieru m-tuic \
    m-ikev2 m-dnsboost m-dnstt m-reality m-slipstream \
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
info "Keeping existing Unix user accounts for operator review."
# Keep system users, including trials: a name prefix alone does not prove
# ownership of a Unix account. The operator can remove known VPN users later.

# ---------- restore /root/.profile (no auto-menu) ----------
# v2.48: only strip the AutoVPN-Pro auto-menu lines — the old version
# overwrote the whole file and destroyed the user's own .profile.
if [[ -f /root/.profile ]]; then
    cp -f /root/.profile "/root/.profile.autovpn-backup-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    _profile=$(mktemp /root/.profile.XXXXXX) || exit 1
    if ! sed '/^# AutoVPN-Pro login menu$/,/^# End AutoVPN-Pro login menu$/d; /^menu$/d' /root/.profile >"$_profile" ||
        ! cat "$_profile" >/root/.profile; then
        rm -f "$_profile"
        exit 1
    fi
    rm -f "$_profile"
fi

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
