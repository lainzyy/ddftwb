#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/ssh.sh
#  SSH + WebSocket + BadVPN UDPGW + UDP Custom.
#
#  Downloads: exactly the old AutoscriptXRAY methods —
#  release deps-v2 at
#  https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/
#  (dropbear-bin_2019.78-2build1_amd64.deb, dropbear_2019.78-2build1_all.deb,
#  badvpn-udpgw, udp-custom-linux-amd64). Go WebSocket services are
#  built from internal/go in the repo, as the old script does.
#
#  Transport note: the SSH WS services implement a minimal HTTP 101
#  upgrade tunnel (the kind injector-style clients expect). They do
#  NOT implement RFC 6455 WebSocket framing.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

BASE_DIR="$REPO_DIR"
[[ -d "$BASE_DIR" ]] || BASE_DIR="$SCRIPT_DIR"

DEPS_VERSION="deps-v2"
RELEASE_URL="https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/${DEPS_VERSION}"

[[ -f "$BASE_DIR/config/issue.net" ]] || { err "issue.net not found in $BASE_DIR/config."; exit 1; }

run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing SSH dependencies" apt install -y openssh-server curl wget python3 screen git golang-go \
    libtomcrypt1 libtommath1 || warn "Some SSH dependencies failed to install."
mkdir -p /usr/local/bin

# ---------- Dropbear (old repo's exact release files) ----------
step "Installing Dropbear..."
systemctl stop dropbear 2>/dev/null || true
apt purge -y dropbear dropbear-bin >/dev/null 2>&1 || true
rm -f /usr/sbin/dropbear /usr/bin/dbclient /usr/bin/dropbearkey
cd /tmp || exit 1
download "${RELEASE_URL}/dropbear-bin_2019.78-2build1_amd64.deb" dropbear-bin.deb \
    || { err "Failed to download dropbear-bin."; exit 1; }
download "${RELEASE_URL}/dropbear_2019.78-2build1_all.deb" dropbear.deb \
    || { err "Failed to download dropbear."; exit 1; }
dpkg -i dropbear-bin.deb dropbear.deb >/dev/null 2>&1 || warn "dpkg reported an error for Dropbear."
DROPBEAR_VER=$(dropbear -V 2>&1 || true)
echo "$DROPBEAR_VER" | grep -q "2019.78" || warn "Unexpected Dropbear version: $DROPBEAR_VER"

mkdir -p /etc/dropbear
[[ -f /etc/dropbear/dropbear_rsa_host_key ]] || \
    dropbearkey -t rsa -f /etc/dropbear/dropbear_rsa_host_key >/dev/null 2>&1
[[ -f /etc/dropbear/dropbear_ecdsa_host_key ]] || \
    dropbearkey -t ecdsa -f /etc/dropbear/dropbear_ecdsa_host_key >/dev/null 2>&1

# ---------- SSH banner ----------
cp "$BASE_DIR/config/issue.net" /etc/issue.net
chmod 644 /etc/issue.net

# ---------- Dropbear config + service ----------
cat > /etc/default/dropbear <<'EOF'
NO_START=0
DROPBEAR_PORT=109
DROPBEAR_EXTRA_ARGS="-p 143 -W 65536 -b /etc/issue.net"
DROPBEAR_RECEIVE_WINDOW=65536
EOF
cat > /etc/systemd/system/dropbear.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=Dropbear SSH Server
After=network.target

[Service]
ExecStart=/usr/sbin/dropbear -E -F -p 109 -p 143 -W 65536 -b /etc/issue.net
Restart=always

[Install]
WantedBy=multi-user.target
EOF

# ---------- Go WebSocket services (built from internal/go, as before) ----------
step "Building Go WebSocket services..."
command -v go >/dev/null 2>&1 || run_with_progress "Installing Go" apt install -y golang-go || true
cd "$BASE_DIR/internal/go" || { err "internal/go not found."; exit 1; }
go build -ldflags="-s -w" -o /usr/local/bin/dropbearws ./dropbear-ws \
    || { err "Failed to build dropbearws."; exit 1; }
go build -ldflags="-s -w" -o /usr/local/bin/stunnelws ./stunnel-ws \
    || { err "Failed to build stunnelws."; exit 1; }
chmod +x /usr/local/bin/dropbearws /usr/local/bin/stunnelws
cp "$BASE_DIR/internal/go/dropbear-ws.service" /etc/systemd/system/dropbear-ws.service
cp "$BASE_DIR/internal/go/stunnel-ws.service" /etc/systemd/system/stunnel-ws.service

# ---------- Python WebSocket services (fallback implementation) ----------
# Installed but NOT started by default: the Go services above already
# listen on 2082/2096. To use the Python services instead, stop
# dropbear-ws/stunnel-ws and enable ws-dropbear/ws-stunnel.
cp "$BASE_DIR/sshws/ws-dropbear.py" /usr/local/bin/ws-dropbear.py
cp "$BASE_DIR/sshws/ws-stunnel.py" /usr/local/bin/ws-stunnel.py
chmod +x /usr/local/bin/ws-dropbear.py /usr/local/bin/ws-stunnel.py
cp "$BASE_DIR/sshws/ws-dropbear.service" /etc/systemd/system/ws-dropbear.service
cp "$BASE_DIR/sshws/ws-stunnel.service" /etc/systemd/system/ws-stunnel.service

# ---------- BadVPN UDPGW (old repo's exact release file) ----------
step "Installing BadVPN UDPGW..."
download "${RELEASE_URL}/badvpn-udpgw" /usr/local/bin/badvpn-udpgw \
    || { err "Failed to download BadVPN UDPGW."; exit 1; }
chmod +x /usr/local/bin/badvpn-udpgw
cp "$BASE_DIR/sshws/udpgw.service" /etc/systemd/system/udpgw.service

# ---------- UDP Custom (old repo's exact release file) ----------
step "Installing UDP Custom..."
download "${RELEASE_URL}/udp-custom-linux-amd64" /usr/local/bin/udp-custom \
    || { err "Failed to download UDP Custom."; exit 1; }
chmod +x /usr/local/bin/udp-custom
mkdir -p /etc/udp-custom
cp "$BASE_DIR/config/udp-custom.json" /etc/udp-custom/config.json
chmod 644 /etc/udp-custom/config.json
cp "$BASE_DIR/sshws/udp-custom.service" /etc/systemd/system/udp-custom.service

# ---------- permissions (644: services must be able to read them) ----------
chmod 644 /etc/systemd/system/dropbear.service /etc/systemd/system/dropbear-ws.service \
          /etc/systemd/system/stunnel-ws.service /etc/systemd/system/ws-dropbear.service \
          /etc/systemd/system/ws-stunnel.service /etc/systemd/system/udpgw.service \
          /etc/systemd/system/udp-custom.service

# ---------- SSH login guard (limits hook — see tools/check-limits.sh) ----------
# Non-root interactive logins run /etc/profile.d/vpn-limit.sh, which
# blocks the login when the account is over its connection limit.
# (Root is never blocked.)
cat > /etc/profile.d/vpn-limit.sh <<'EOF'
#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro login guard: enforces the per-account connection limit.
[[ "$USER" == "root" ]] && return
LIMIT_FILE="/etc/vpn/users/$USER.json"
[[ -f "$LIMIT_FILE" ]] || return
LIMIT=$(grep -o '"conn_limit"[[:space:]]*:[[:space:]]*[0-9]*' "$LIMIT_FILE" | grep -o '[0-9]*$')
[[ -z "$LIMIT" || "$LIMIT" == "0" ]] && return
COUNT=$(who 2>/dev/null | awk -v u="$USER" '$1 == u' | wc -l)
if (( COUNT > LIMIT )); then
    echo ""
    echo "Connection limit reached for $USER (limit: $LIMIT)."
    echo "Too many simultaneous sessions. Disconnect one and try again."
    echo ""
    sleep 2
    exit 1
fi
EOF
chmod +x /etc/profile.d/vpn-limit.sh

# ---------- start services ----------
systemctl daemon-reload
for svc in ssh dropbear dropbear-ws stunnel-ws udpgw udp-custom; do
    systemctl enable "$svc" >/dev/null 2>&1 || warn "Could not enable $svc."
    systemctl restart "$svc" >/dev/null 2>&1 || warn "Could not start $svc."
done
sleep 2
for svc in ssh dropbear dropbear-ws stunnel-ws udpgw udp-custom; do
    systemctl is-active --quiet "$svc" || warn "Service $svc is not active."
done

apt-mark hold dropbear dropbear-bin >/dev/null 2>&1 || true

cat >> /root/log-install.txt <<'EOF'

----------------------------------------
SSH PANEL
----------------------------------------
OpenSSH             : 22
Dropbear            : 109,143
SSH WebSocket       : 2082
SSH SSL WebSocket   : 2096
BadVPN UDPGW        : 7300
UDP Custom          : 1-65535
----------------------------------------
EOF

ok "SSH + WebSocket + UDPGW + UDP Custom installed."
ss -tulnp 2>/dev/null | grep -E '22|109|143|2082|2096|7300|36712' || true
