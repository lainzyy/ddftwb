#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - setup.sh
#  Main installer. Run as root on a fresh VPS:
#    git clone https://github.com/PacketBreaker/AutoVPN-Pro.git
#    cd AutoVPN-Pro && chmod +x setup.sh && ./setup.sh
#
#  Design rules learned from real installs:
#   - every module runs through run_module(): a failed module warns
#     and the install CONTINUES; the menu is always installed.
#   - installer logs go to stderr; setup_domain() prints ONLY the
#     domain on stdout, so it can never corrupt a config value.
#   - service config files are installed 644 (services running as
#     DynamicUser cannot read 600 files).
#   - any `read` under `set -e` must end with `|| true`.
# ==========================================================

set -u
# NOTE: no `set -e` here on purpose — run_module() handles failures.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" || exit 1

source "$SCRIPT_DIR/install/common.sh"
source "$SCRIPT_DIR/theme.sh"

echo "" > /root/log-install.txt 2>/dev/null || true
start_time=$(date +%s)

# ---------- root check ----------
if [[ "${EUID}" -ne 0 ]]; then
    err "This script must be run as root."
    exit 1
fi

# ---------- virtualization check ----------
if [[ "$(systemd-detect-virt 2>/dev/null)" == "openvz" ]]; then
    err "OpenVZ is not supported. Use KVM/VMware."
    exit 1
fi

clear
theme_banner "INSTALLATION"
echo ""
step "AutoVPN-Pro installer starting."
step "Repository: $REPO_URL"

# ---------- server detection (architecture + cloud) ----------
# Detect the CPU architecture and the cloud provider up front, so the
# installer picks the right binaries for this machine and warns about
# the right firewall. On ARM (e.g. Oracle Ampere) the amd64 binaries
# cannot run at all, so the choice is printed clearly here instead of
# failing silently in a module later.
ARCH="$(detect_arch)"
CLOUD="$(detect_cloud)"
step "Detected architecture: $(uname -m) ($ARCH)."
if [[ "$ARCH" == "arm64" ]]; then
    step "ARM64 server — using arm64 builds (Xray/ZiVPN arm64, Dropbear from apt, UDP Custom third-party arm64, BadVPN built from source)."
elif [[ "$ARCH" == "armv7" ]]; then
    step "ARMv7 server — using armv7 builds where available."
else
    step "x86_64 server — using amd64 builds."
fi
if [[ "$CLOUD" == "oracle" ]]; then
    step "Detected cloud: Oracle Cloud (OCI)."
fi

# ---------- firewall / ports warning ----------
# Shown before the install starts (and again at the end): a closed
# cloud firewall is the #1 reason a fresh install "does not work".
print_ports_warning

# ---------- /etc/hosts fix ----------
localip=$(hostname -I 2>/dev/null | awk '{print $1}')
hostname_now=$(hostname)
if ! grep -qw "$hostname_now" /etc/hosts 2>/dev/null; then
    printf '%s %s\n' "$localip" "$hostname_now" >> /etc/hosts
fi

# ---------- directories ----------
mkdir -p /etc/xray /etc/v2ray /etc/vpn/users /var/lib /etc/autoscriptvpn/cache
for f in domain scdomain; do
    touch "/etc/xray/$f" "/etc/v2ray/$f" "/root/$f" 2>/dev/null || true
done
touch /var/lib/ipvps.conf

# ---------- timezone (UTC, neutral default) ----------
ln -fs /usr/share/zoneinfo/UTC /etc/localtime 2>/dev/null || true

# ---------- base dependencies ----------
# This used to run with all output to /dev/null, so the screen sat on
# a frozen "Installing base dependencies..." line for 2-5 minutes and
# looked stuck (it fooled a real install). Now run_with_progress shows
# a live spinner with the last apt line, so the user always sees what
# is being installed; the full apt output is kept in /root/log-install.txt.
run_with_progress "Updating package lists" apt update -y \
    || warn "apt update failed; continuing."
run_with_progress "Base packages" apt install -y curl wget git screen unzip bzip2 gzip coreutils python3 \
    python3-pip iptables iptables-persistent netfilter-persistent vnstat \
    openssl jq socat cron lsof gnupg ca-certificates qrencode \
    resolvconf || warn "Some base packages failed to install."

# ---------- domain ----------
clear
theme_banner "DOMAIN SETUP"
echo ""
domain="$(setup_domain)"
step "Domain set: $domain"
echo ""
ns_domain="$(setup_slowdns_domain)"
step "SlowDNS NS domain set: $ns_domain"
step "Remember: add an NS record at your DNS provider: $ns_domain NS -> $domain"
sleep 1

# ---------- ask about Web UI and Telegram ----------
INSTALL_WEBUI="y"
INSTALL_TELEGRAM="y"
read -rp "Install the Web UI (login panel)? [Y/n]: " _ans || true
[[ "${_ans,,}" == "n" ]] && INSTALL_WEBUI="n"
read -rp "Install the Telegram bot (needs a bot token later)? [Y/n]: " _ans || true
[[ "${_ans,,}" == "n" ]] && INSTALL_TELEGRAM="n"

# ---------- run installer modules ----------
# Repo checkouts lose the exec bit: make every module executable first,
# otherwise run_module() would skip them all as "not found" (this left a
# real install with a menu but zero services installed).
chmod +x "$SCRIPT_DIR"/install/*.sh 2>/dev/null || true
# Total module count for the numbered progress headers. Web UI and
# Telegram are optional, so count only the ones actually enabled.
MODULE_TOTAL=19
[[ "$INSTALL_WEBUI" == "y" ]] && MODULE_TOTAL=$(( MODULE_TOTAL + 1 ))
[[ "$INSTALL_TELEGRAM" == "y" ]] && MODULE_TOTAL=$(( MODULE_TOTAL + 1 ))
run_module "NGINX Reverse Proxy" "$SCRIPT_DIR/install/nginx.sh"
run_module "Xray Core + SSL"     "$SCRIPT_DIR/install/xray.sh"
run_module "VLESS Reality (TCP 8443)" "$SCRIPT_DIR/install/reality.sh"
run_module "SSH + WebSocket"     "$SCRIPT_DIR/install/ssh.sh"
run_module "stunnel (raw SSH over TLS)" "$SCRIPT_DIR/install/stunnel.sh"
run_module "WireGuard"           "$SCRIPT_DIR/install/wg.sh"
run_module "UDP ZiVPN"           "$SCRIPT_DIR/install/zivpn.sh"
run_module "OpenVPN"             "$SCRIPT_DIR/install/openvpn.sh"
run_module "SlowDNS (DNSTT)"     "$SCRIPT_DIR/install/slowdns.sh"
run_module "DNS Boost (parallel DNSTT + V2Ray)" "$SCRIPT_DIR/install/dnsboost.sh"
run_module "Slipstream (QUIC over DNS)" "$SCRIPT_DIR/install/slipstream.sh"
run_module "Hysteria2 (QUIC/UDP)" "$SCRIPT_DIR/install/hysteria.sh"
run_module "AnyTLS (sing-box)"   "$SCRIPT_DIR/install/anytls.sh"
run_module "Juicity (QUIC/UDP)"  "$SCRIPT_DIR/install/juicity.sh"
run_module "Mieru (obfuscated)"  "$SCRIPT_DIR/install/mieru.sh"
run_module "TUIC (sing-box)"     "$SCRIPT_DIR/install/tuic.sh"
run_module "IKEv2/IPsec (StrongSwan)" "$SCRIPT_DIR/install/ikev2.sh"
run_module "mKCP + XHTTP-H3 ports" "$SCRIPT_DIR/install/mkcp-xhttp.sh"
run_module "HAProxy"             "$SCRIPT_DIR/install/haproxy.sh"
if [[ "$INSTALL_WEBUI" == "y" ]]; then
    run_module "Web UI"          "$SCRIPT_DIR/install/webui.sh"
fi
if [[ "$INSTALL_TELEGRAM" == "y" ]]; then
    run_module "Telegram Bot"    "$SCRIPT_DIR/install/telegram.sh"
fi
run_module "Account Limits"      "$SCRIPT_DIR/install/limits.sh"

# ---------- install menu, sub-menus, tools (ALWAYS, even on failures) ----------
step "Installing the menu and tools..."
mkdir -p /etc/autoscriptvpn/{ssh,xray,wg,udp,tools,webui,hysteria,anytls,juicity,mieru,tuic,ikev2,dnsboost,reality,slipstream}

cp -f "$SCRIPT_DIR/theme.sh" /etc/autoscriptvpn/theme.sh
cp -f "$SCRIPT_DIR/lib.sh"   /etc/autoscriptvpn/lib.sh
cp -f "$SCRIPT_DIR/menu.sh"  /etc/autoscriptvpn/menu.sh
cp -f "$SCRIPT_DIR/uninstall.sh" /etc/autoscriptvpn/uninstall.sh
cp -f "$SCRIPT_DIR/VERSION" /etc/autoscriptvpn/VERSION 2>/dev/null || true
cp -rf "$SCRIPT_DIR/ssh/"*  /etc/autoscriptvpn/ssh/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/xray/"* /etc/autoscriptvpn/xray/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/wg/"*   /etc/autoscriptvpn/wg/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/udp/"*  /etc/autoscriptvpn/udp/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/hysteria/"* /etc/autoscriptvpn/hysteria/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/anytls/"* /etc/autoscriptvpn/anytls/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/juicity/"* /etc/autoscriptvpn/juicity/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/mieru/"* /etc/autoscriptvpn/mieru/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/tuic/"* /etc/autoscriptvpn/tuic/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/ikev2/"* /etc/autoscriptvpn/ikev2/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/dnsboost/"* /etc/autoscriptvpn/dnsboost/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/reality/"* /etc/autoscriptvpn/reality/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/slipstream/"* /etc/autoscriptvpn/slipstream/ 2>/dev/null || true
cp -rf "$SCRIPT_DIR/tools/"* /etc/autoscriptvpn/tools/ 2>/dev/null || true
if [[ -d "$SCRIPT_DIR/install" ]]; then
    mkdir -p /etc/autoscriptvpn/install
    cp -rf "$SCRIPT_DIR/install/"* /etc/autoscriptvpn/install/ 2>/dev/null || true
fi
if [[ -d "$SCRIPT_DIR/webui" ]]; then
    cp -rf "$SCRIPT_DIR/webui/"* /etc/autoscriptvpn/webui/ 2>/dev/null || true
fi

# Repo checkouts lose the exec bit — make sure every installed tool is
# executable, otherwise the menu reports "not found" for it. This must
# cover the extensionless submenu scripts (m-ssh, m-zivpn, ...) too, not
# just *.sh: a copy that only took *.sh left every submenu missing and
# option 7 closed the whole SSH session (menu.sh runs `exec menu`).
chmod 755 /etc/autoscriptvpn/ssh/*.sh /etc/autoscriptvpn/xray/*.sh \
          /etc/autoscriptvpn/wg/*.sh /etc/autoscriptvpn/udp/*.sh \
          /etc/autoscriptvpn/hysteria/*.sh /etc/autoscriptvpn/anytls/*.sh \
          /etc/autoscriptvpn/juicity/*.sh /etc/autoscriptvpn/mieru/*.sh \
          /etc/autoscriptvpn/tuic/*.sh /etc/autoscriptvpn/ikev2/*.sh \
          /etc/autoscriptvpn/dnsboost/*.sh /etc/autoscriptvpn/reality/*.sh /etc/autoscriptvpn/slipstream/*.sh \
          /etc/autoscriptvpn/tools/*.sh /etc/autoscriptvpn/uninstall.sh \
          /etc/autoscriptvpn/ssh/m-ssh /etc/autoscriptvpn/xray/m-vmess \
          /etc/autoscriptvpn/xray/m-vless /etc/autoscriptvpn/xray/m-trojan \
          /etc/autoscriptvpn/xray/m-ssws /etc/autoscriptvpn/wg/m-wg \
          /etc/autoscriptvpn/udp/m-zivpn /etc/autoscriptvpn/hysteria/m-hysteria \
          /etc/autoscriptvpn/anytls/m-anytls /etc/autoscriptvpn/juicity/m-juicity \
          /etc/autoscriptvpn/mieru/m-mieru /etc/autoscriptvpn/tuic/m-tuic \
          /etc/autoscriptvpn/ikev2/m-ikev2 /etc/autoscriptvpn/dnsboost/m-dnsboost \
          /etc/autoscriptvpn/reality/m-reality /etc/autoscriptvpn/slipstream/m-slipstream \
          /etc/autoscriptvpn/tools/tools-menu \
          2>/dev/null || true
chmod 644 /etc/autoscriptvpn/theme.sh /etc/autoscriptvpn/lib.sh

# Menu entry points. These are SYMLINKS to /etc/autoscriptvpn/menu.sh,
# not copies: a copy goes stale the moment the installed menu is
# updated (that left /usr/bin/menu on the old layout while the
# installed menu was already fixed — a real bug found 2026-11-30).
# A symlink always runs the current installed menu.
ln -sf /etc/autoscriptvpn/menu.sh /usr/bin/menu
ln -sf /etc/autoscriptvpn/menu.sh /usr/local/bin/vpn
chmod 755 /etc/autoscriptvpn/menu.sh 2>/dev/null || true
for m in m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn m-hysteria m-anytls m-juicity m-mieru m-tuic m-ikev2 m-dnsboost m-reality m-slipstream tools-menu; do
    src=""
    for d in ssh xray wg udp hysteria anytls juicity mieru tuic ikev2 dnsboost reality slipstream tools; do
        [[ -f "$SCRIPT_DIR/$d/$m" ]] && src="$SCRIPT_DIR/$d/$m"
    done
    [[ -n "$src" ]] && install -m 755 "$src" "/usr/bin/$m"
done
for t in backup.sh speedtest.sh domain.sh running.sh list-users.sh online.sh; do
    [[ -f "$SCRIPT_DIR/tools/$t" ]] && install -m 755 "$SCRIPT_DIR/tools/$t" "/usr/bin/$t"
done

# Verify the copyright line survived in every installed file.
for f in /etc/autoscriptvpn/theme.sh /etc/autoscriptvpn/lib.sh \
         /etc/autoscriptvpn/menu.sh /etc/autoscriptvpn/uninstall.sh; do
    verify_copyright "$f"
done

# ---------- install marker ----------
mkdir -p /etc/vpn
printf 'AutoVPN-Pro installed %s\n' "$(date -u +%F)" > /etc/vpn/.autovpn-installed

# ---------- auto menu on root login ----------
cat > /root/.profile <<'EOF'
if [ "$BASH" ]; then
    if [ -f ~/.bashrc ]; then
        . ~/.bashrc
    fi
fi

clear
menu
EOF
chmod 644 /root/.profile

# ---------- finish ----------
end_time=$(date +%s)
elapsed=$(( end_time - start_time ))

clear
theme_banner "INSTALLATION DONE"
echo ""
echo "  Services (live status — checked just now):"
print_svc() {  # print_svc UNIT LABEL — live ✔ ACTIVE / ✗ OFFLINE
    local unit="$1" label="$2"
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
        printf '  %-44s \033[1;38;5;48m✔ ACTIVE\033[0m\n' "$label"
    else
        printf '  %-44s \033[1;38;5;203m✗ OFFLINE\033[0m\n' "$label"
    fi
}
print_svc xray "Xray (VMess/VLESS/Trojan/Shadowsocks)"
print_svc nginx "Nginx"
print_svc dropbear "Dropbear (SSH)"
print_svc dropbear-ws "SSH WS (Dropbear WebSocket)"
print_svc stunnel-ws "SSH WSS (Stunnel WebSocket)"
print_svc haproxy "HAProxy (front door)"
print_svc wg-quick@wg0 "WireGuard"
print_svc openvpn-server@server "OpenVPN"
print_svc zivpn "UDP ZiVPN"
print_svc udp-custom "UDP Custom"
print_svc udpgw "BadVPN UDPGW"
print_svc slowdns "SlowDNS (DNSTT)"
print_svc hysteria-server "Hysteria2 (QUIC/UDP 443)"
print_svc sing-box "AnyTLS (sing-box, TCP 443)"
echo -e "  Web UI              : ${INSTALL_WEBUI}"
echo -e "  Telegram Bot        : ${INSTALL_TELEGRAM}"
echo ""
echo -e " Installation time   : $(( elapsed / 60 )) minutes $(( elapsed % 60 )) seconds"
echo ""
print_ports_warning
if [[ ${#FAILED_MODULES[@]} -gt 0 ]]; then
    warn "These modules failed (the menu was still installed):"
    for m in "${FAILED_MODULES[@]}"; do echo "  - $m"; done
    echo "Re-run the matching install/<module>.sh script to retry one."
    echo ""
fi
theme_footer
echo ""
echo -e "Open the menu any time with:  menu   (or: vpn)"
echo -e "Web UI (if installed):       https://<your-domain>/panel/"
echo -e "A reboot is recommended:     reboot"
echo ""
