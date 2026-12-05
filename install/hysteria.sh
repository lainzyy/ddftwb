#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/hysteria.sh
#  Installs Hysteria2 (QUIC/UDP proxy) on UDP port 443.
#
#  Hysteria2 is UDP-only, so it does NOT conflict with HAProxy
#  or nginx on TCP 443 — same port number, different protocol.
#  It reuses the Let's Encrypt certificate at /etc/xray/cert.crt
#  + /etc/xray/private.key (the service runs as root, so the
#  root-only key is readable). Auth is per-user passwords
#  (userpass), managed by hysteria/rebuild-config.sh from
#  /etc/hysteria/users.db. No per-user GB limit is built into
#  Hysteria2 — limits are enforced by the project's own tooling
#  (check-limits.sh locks the account; the record is kept).
#
#  CRITICAL iptables note: the udp-custom catch-all DNAT
#  (UDP 1:7299 -> 36712) swallows UDP 443, so an ACCEPT rule
#  for UDP 443 must sit BEFORE the DNAT in PREROUTING — the
#  same bug already found live with ZiVPN 5667 / WireGuard
#  51820 / OpenVPN 1194 (v2.21).
#
#  Binary: HyNetworks/hysteria (successor of apernet/hysteria),
#  official releases publish hysteria-linux-amd64 / -arm64 / -arm.
#  There is no arm64 build in the old AutoscriptXRAY repo, so the
#  upstream release is used directly (same as the ARM64 situation
#  for Xray/ZiVPN in v2.21).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

step "Installing Hysteria2..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

systemctl stop hysteria-server >/dev/null 2>&1 || true

step "Downloading Hysteria2 binary..."
ARCH="$(detect_arch)"
# Pinned Hysteria version (v2.52): versioned URL so the SHA-256 in
# install/checksums.sha256 is stable — the old "latest" URL could not
# be pinned. Bump HY_VER + the hashes together.
HY_VER="2.14.0"
if [[ "$ARCH" == "amd64" ]]; then
    HY_URL="https://github.com/HyNetworks/hysteria/releases/download/app/v${HY_VER}/hysteria-linux-amd64"
elif [[ "$ARCH" == "arm64" ]]; then
    HY_URL="https://github.com/HyNetworks/hysteria/releases/download/app/v${HY_VER}/hysteria-linux-arm64"
else
    HY_URL="https://github.com/HyNetworks/hysteria/releases/download/app/v${HY_VER}/hysteria-linux-arm"
fi
# v2.55: download to a temp file and `install` it into place.
# `curl -o` directly onto /usr/local/bin/hysteria fails with ETXTBSY
# (curl error 23, "Text file busy") when Hysteria2 is already running
# from that path on a re-run — the same failure that aborted the SSH
# module on 2026-12-05. `install` unlinks and recreates the file, so
# a running binary is never truncated in place.
download "$HY_URL" /tmp/hysteria \
    || { err "Failed to download the Hysteria2 binary."; exit 1; }
# Versioned URL (v2.52): verify_sha256 fails loudly on a mismatch.
verify_sha256 /tmp/hysteria "hysteria-$ARCH" || exit 1
install -m 755 /tmp/hysteria /usr/local/bin/hysteria \
    || { err "Failed to install the Hysteria2 binary."; exit 1; }
rm -f /tmp/hysteria
chmod +x /usr/local/bin/hysteria
[[ -f /usr/local/bin/hysteria ]] || { err "Hysteria2 binary missing after download."; exit 1; }
HY_VER=$(/usr/local/bin/hysteria version 2>/dev/null | head -n1 || echo "unknown")

if ss -ulnp 2>/dev/null | grep -q ":443 "; then
    warn "Something already listens on UDP 443 — Hysteria2 may fail to bind."
fi

mkdir -p /etc/hysteria
touch /etc/hysteria/users.db
chmod 600 /etc/hysteria/users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# No default user is created; a fresh install starts empty.

# UDP buffer tuning (QUIC needs large buffers; same as ZiVPN).
sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Write the base config (users are filled in by rebuild-config.sh).
if [[ -f "$SCRIPT_DIR/hysteria/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/hysteria/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal config."
fi
# Fallback: if the config is still missing (rebuild script absent or
# failed), write a minimal one directly so the service can start.
# A fresh install has zero users, which is valid — the service runs
# and users are added later (each add regenerates the config).
# NOTE (v2.52): this fallback writes a RANDOM `placeholder` userpass
# credential below. It is never shown to the admin, it is not a real
# user, and it is valid only until the first rebuild (every add /
# delete / renew regenerates the config from users.db and drops it).
# It exists only so Hysteria2 starts with a non-empty auth list on a
# fresh install with zero users.
if [[ ! -f /etc/hysteria/config.yaml ]]; then
    _ph=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
    # Traffic Stats API secret (v2.49) — same file the rebuild script
    # uses, so the fallback config and the rebuilt config agree.
    _hy_secret=""
    if [[ -s /etc/hysteria/traffic-stats.secret ]]; then
        _hy_secret=$(cat /etc/hysteria/traffic-stats.secret 2>/dev/null | tr -d '[:space:]')
    else
        _hy_secret=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
        printf '%s\n' "$_hy_secret" > /etc/hysteria/traffic-stats.secret 2>/dev/null || _hy_secret=""
        chmod 600 /etc/hysteria/traffic-stats.secret 2>/dev/null || true
    fi
    {
        echo "# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved."
        echo "# AutoVPN-Pro - Hysteria2 server config (generated — do not edit by hand)."
        echo "listen: :443"
        echo "tls:"
        echo "  cert: /etc/xray/cert.crt"
        echo "  key: /etc/xray/private.key"
        echo "auth:"
        echo "  type: userpass"
        echo "  userpass:"
        # Placeholder credential — random, never shown to the admin,
        # replaced on the first rebuild (see the NOTE above).
        echo "    placeholder: $_ph"
        if [[ -n "$_hy_secret" ]]; then
            echo "trafficStats:"
            echo "  listen: 127.0.0.1:10294"
            echo "  secret: $_hy_secret"
        fi
        echo "masquerade:"
        echo "  type: proxy"
        echo "  proxy:"
        echo "    url: https://www.bing.com/"
        echo "    rewriteHost: true"
    } > /etc/hysteria/config.yaml
    chmod 600 /etc/hysteria/config.yaml
fi

cat > /etc/systemd/system/hysteria-server.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=Hysteria2 VPN Server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/hysteria
ExecStart=/usr/local/bin/hysteria server -c /etc/hysteria/config.yaml
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/hysteria-server.service

# Protect UDP 443 from the udp-custom catch-all DNAT: port 443 falls
# inside the DNAT range (1:7299), so without this ACCEPT a direct
# Hysteria2 connection would be DNATed to udp-custom (36712) and
# never reach hysteria. ACCEPT stops PREROUTING here, so the packet
# goes to hysteria untouched. (Same pattern as v2.21 for 5667/51820/1194.)
iptables -t nat -D PREROUTING -p udp --dport 443 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 443 -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 443 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# Hysteria2 needs the Let's Encrypt cert (the config references
# /etc/xray/cert.crt + /etc/xray/private.key). If LE issuance
# failed, the service would fail to start while the module
# printed ok — same class as the stunnel bug (v2.45). Verify
# the cert exists before starting, and the UDP 443 listener
# after.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — Hysteria2 cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    exit 1
fi

enable_service hysteria-server
# Verify the listener — the service can report active while not
# bound (missing cert, bind failure). Retry a few times, then
# fail loudly instead of printing ok for a dead service.
_HY_OK=0
for _i in 1 2 3; do
    if ss -uln 2>/dev/null | grep -q ':443 '; then _HY_OK=1; break; fi
    sleep 2
    systemctl restart hysteria-server >/dev/null 2>&1 || true
done
if (( _HY_OK == 0 )); then
    warn "Hysteria2 is not listening on UDP 443 after 3 attempts — check 'systemctl status hysteria-server'."
    exit 1
fi
ok "Hysteria2 installed ($HY_VER). UDP port 443 | Config: /etc/hysteria/config.yaml | Users: /etc/hysteria/users.db"
