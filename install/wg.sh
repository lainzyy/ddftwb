#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/wg.sh
#  Installs WireGuard + initial wg0 configuration.
#  Same method as the AutoscriptXRAY base (apt packages,
#  10.66.66.1/24, port 51820).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing WireGuard..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing WireGuard" apt install -y wireguard wireguard-tools qrencode || warn "Some WireGuard packages failed to install."
# Debian 10 (buster) only has WireGuard in buster-backports (needs the kernel module via DKMS).
if ! command -v wg >/dev/null 2>&1; then
    detect_os
    if [[ "$OS_ID" == "debian" && "$OS_CODENAME" == "buster" ]]; then
        warn "Debian 10: installing WireGuard from buster-backports..."
        echo "deb http://archive.debian.org/debian buster-backports main" > /etc/apt/sources.list.d/autovpn-backports.list
        run_with_progress "Updating package lists" apt update -y || true
        run_with_progress "Installing WireGuard (backports)" apt install -y -t buster-backports wireguard wireguard-tools "linux-headers-$(uname -r)" || true
    fi
fi
command -v wg >/dev/null 2>&1 || { err "WireGuard tools are not available on this OS/kernel."; exit 1; }
modprobe wireguard >/dev/null 2>&1 || true

mkdir -p /etc/wireguard
cd /etc/wireguard || exit 1

# v2.47: a re-run must NOT rotate the server key or wipe peers. Reuse
# the existing private key when present; only generate on first install.
if [[ -s private.key ]]; then
    privkey=$(cat private.key)
    pubkey=$(printf '%s' "$privkey" | wg pubkey)
    printf '%s\n' "$pubkey" > public.key
    chmod 600 private.key
    chmod 644 public.key
    step "Reusing existing WireGuard private key (re-run keeps peers and server key)."
else
    privkey=$(wg genkey)
    pubkey=$(printf '%s' "$privkey" | wg pubkey)
    printf '%s\n' "$privkey" > private.key
    printf '%s\n' "$pubkey" > public.key
    chmod 600 private.key
    chmod 644 public.key
fi

interface=$(default_iface)
if [[ -z "$interface" ]]; then
    err "Failed to detect the default network interface."
    exit 1
fi

# v2.47: never overwrite an existing wg0.conf — it holds every peer.
# Only write the [Interface] section on first install.
if [[ -f wg0.conf ]] && grep -q '^\[Interface\]' wg0.conf; then
    step "Reusing existing wg0.conf (peers preserved)."
else
cat > wg0.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Interface]
Address = 10.66.66.1/24
ListenPort = 51820
PrivateKey = $privkey
PostUp = iptables -A FORWARD -i wg0 -j ACCEPT; iptables -A FORWARD -o wg0 -j ACCEPT; iptables -t nat -A POSTROUTING -o $interface -j MASQUERADE
PostDown = iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -j ACCEPT; iptables -t nat -D POSTROUTING -o $interface -j MASQUERADE
# NOTE: no SaveConfig here on purpose. With SaveConfig = true,
# `wg-quick down` writes the RUNNING config back over wg0.conf,
# so a peer added to the file (wg-add.sh) is wiped by the very
# restart meant to load it, and a peer removed from the file
# (wg-del.sh) is resurrected by the restart. The config file is
# the source of truth; the scripts manage it, not wg-quick.
EOF
chmod 600 wg0.conf
fi

cat > /etc/sysctl.d/30-wg.conf <<'EOF'
net.ipv4.ip_forward=1
EOF
sysctl --system >/dev/null 2>&1 || true

wg-quick strip wg0 >/dev/null 2>&1 || { err "Invalid WireGuard configuration."; exit 1; }

# Protect WireGuard's UDP port from the udp-custom catch-all DNAT:
# port 51820 falls inside the DNAT range (7301:65535), so without
# this ACCEPT a WireGuard connection would be DNATed to udp-custom
# (36712) and never reach wg0. ACCEPT stops PREROUTING here.
# (v2.21, same bug as ZiVPN 5667, found live on Oracle.)
iptables -t nat -D PREROUTING -p udp --dport 51820 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 51820 -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 51820 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

enable_service wg-quick@wg0
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound. One retry,
# then fail loudly instead of printing ok for a dead service.
_WG_OK=0
for _i in 1 2; do
    if ss -uln 2>/dev/null | grep -q ':51820 '; then _WG_OK=1; break; fi
    sleep 2
    systemctl restart wg-quick@wg0 >/dev/null 2>&1 || true
done
if (( _WG_OK == 0 )); then
    warn "WireGuard is not listening on UDP 51820 after 2 attempts — check 'systemctl status wg-quick@wg0'."
    exit 1
fi

touch /root/log-install.txt
grep -q "WireGuard" /root/log-install.txt 2>/dev/null || \
    echo "WireGuard        : 51820" >> /root/log-install.txt

ok "WireGuard installed and active on port 51820."
