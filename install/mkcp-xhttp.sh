#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/mkcp-xhttp.sh
#  Firewall rules for the Xray mKCP and XHTTP-H3 inbounds.
#
#  VMess-mKCP (UDP 16491), VLESS-mKCP (UDP 16492) and
#  VLESS-XHTTP-H3 (UDP 16493) all listen directly on UDP —
#  they bypass HAProxy and nginx entirely. But they fall
#  inside the udp-custom catch-all DNAT (UDP 1:7299 and
#  7301:65535), so ACCEPT rules for all three ports must sit
#  BEFORE the DNAT in PREROUTING — the same bug already
#  found live with Hysteria2 443 / ZiVPN 5667 / WireGuard
#  51820 / OpenVPN 1194 (v2.21).
#
#  This is a separate module (not part of install/xray.sh)
#  because it must run AFTER the SSH module installs
#  udp-custom: the ACCEPT rules are inserted at the TOP of
#  PREROUTING (-I 1), above the DNAT, and re-running them is
#  idempotent.
#
#  The inbounds themselves live in config/xray.json (the
#  template) and are installed by install/xray.sh; the mKCP
#  mask seed is generated there too (/etc/vpn/mkcp.conf).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

step "Opening mKCP + XHTTP-H3 ports (UDP 16491/16492/16493)..."
for _p in 16491 16492 16493; do
    iptables -t nat -D PREROUTING -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
    iptables -t nat -C PREROUTING -p udp --dport "$_p" -j ACCEPT 2>/dev/null || \
    iptables -t nat -I PREROUTING 1 -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
done
netfilter-persistent save >/dev/null 2>&1 || true

# UDP buffer tuning (mKCP benefits from large buffers; same as Hysteria2).
sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Verify the inbounds are actually listening — the ACCEPT rules above
# are useless if Xray never opened the ports. (v2.52: this module used
# to print success without checking.) Xray runs before this module in
# setup.sh, so the inbounds must be up by now.
for _p in 16491 16492 16493; do
    if ! ss -uln 2>/dev/null | grep -q ":$_p "; then
        err "mKCP/XHTTP-H3 inbound UDP $_p is NOT listening — check 'systemctl status xray'."
        exit 1
    fi
done

ok "mKCP + XHTTP-H3 ports open. VMess-mKCP UDP 16491 | VLESS-mKCP UDP 16492 | VLESS-XHTTP-H3 UDP 16493"
