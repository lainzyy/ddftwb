#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/zivpn.sh
#  Installs UDP ZiVPN (port 5667).
#
#  Download: exactly the old AutoscriptXRAY method —
#  https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/udp-zivpn-linux-amd64
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

step "Installing UDP ZiVPN..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."
run_with_progress "Installing ZiVPN dependencies" apt-get install -y wget curl openssl net-tools ufw iptables-persistent || warn "Some ZiVPN dependencies failed to install."

systemctl stop zivpn >/dev/null 2>&1 || true

step "Downloading ZiVPN binary..."
download "https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/udp-zivpn-linux-amd64" /usr/local/bin/zivpn \
    || { err "Failed to download the ZiVPN binary."; exit 1; }
chmod +x /usr/local/bin/zivpn
[[ -f /usr/local/bin/zivpn ]] || { err "ZiVPN binary missing after download."; exit 1; }

if ss -lunp 2>/dev/null | grep -q ":5667"; then
    err "Port 5667 is already in use."
    exit 1
fi

mkdir -p /etc/zivpn
touch /etc/zivpn/users.db
# No default test user is created (the old script added "testuser";
# a fresh install starts with an empty user database).
: > /etc/zivpn/users.db

step "Generating ZiVPN certificate..."
openssl req -new -newkey rsa:4096 -days 3650 -nodes -x509 \
    -subj "/C=US/ST=State/L=City/O=AutoVPN-Pro/OU=UDP/CN=zivpn" \
    -keyout /etc/zivpn/zivpn.key -out /etc/zivpn/zivpn.crt >/dev/null 2>&1 \
    || warn "ZiVPN certificate generation failed."

cat > /etc/zivpn/config.json <<'EOF'
{
  "listen": ":5667",
  "cert": "/etc/zivpn/zivpn.crt",
  "key": "/etc/zivpn/zivpn.key",
  "obfs": "zivpn",
  "auth": {
    "mode": "passwords",
    "config": []
  }
}
EOF
chmod 644 /etc/zivpn/config.json

sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

cat > /etc/systemd/system/zivpn.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=ZiVPN VPN Server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/zivpn
ExecStart=/usr/local/bin/zivpn server -c /etc/zivpn/config.json
Restart=always
RestartSec=3
Environment=ZIVPN_LOG_LEVEL=info

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/zivpn.service

# Redirect the UDP game/VPN port range to ZiVPN (as the old script does).
# Insert at the TOP of PREROUTING (-I 1), never append: udp-custom
# installs a catch-all DNAT (all UDP -> 36712) and iptables uses the
# first match, so an appended rule would never fire — ZiVPN traffic
# would be swallowed by udp-custom instead.
iptables -t nat -D PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

enable_service zivpn
ok "ZiVPN installed. UDP port 5667 | Config: /etc/zivpn/config.json | Users: /etc/zivpn/users.db"
