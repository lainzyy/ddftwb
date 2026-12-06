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
# amd64 keeps the old repo's pinned 2019.78 .deb files exactly.
# ARM has no amd64 .deb in the old repo, and dpkg -i of an amd64
# package on ARM fails and leaves apt broken (unmet dependencies),
# which then breaks every later apt install in the whole setup.
# So on ARM, Dropbear comes from the distro (apt) instead — 2022.83
# on Ubuntu 24.04 arm64 — and the version check below accepts it.
step "Installing Dropbear..."
systemctl stop dropbear 2>/dev/null || true
apt purge -y dropbear dropbear-bin >/dev/null 2>&1 || true
rm -f /usr/sbin/dropbear /usr/bin/dbclient /usr/bin/dropbearkey
ARCH="$(detect_arch)"
if [[ "$ARCH" == "amd64" ]]; then
    cd /tmp || exit 1
    download "${RELEASE_URL}/dropbear-bin_2019.78-2build1_amd64.deb" dropbear-bin.deb \
        || { err "Failed to download dropbear-bin."; exit 1; }
    download "${RELEASE_URL}/dropbear_2019.78-2build1_all.deb" dropbear.deb \
        || { err "Failed to download dropbear."; exit 1; }
    verify_sha256 dropbear-bin.deb "dropbear-bin-amd64" || { rm -f /tmp/dropbear-bin.deb /tmp/dropbear.deb; exit 1; }
    verify_sha256 dropbear.deb "dropbear-all" || { rm -f /tmp/dropbear-bin.deb /tmp/dropbear.deb; exit 1; }
    run_with_progress "Installing Dropbear (amd64 .deb)" dpkg -i dropbear-bin.deb dropbear.deb \
        || warn "dpkg reported an error for Dropbear."
    # v2.52: remove the .deb files — they were left in /tmp on every run.
    rm -f /tmp/dropbear-bin.deb /tmp/dropbear.deb
    DROPBEAR_VER=$(dropbear -V 2>&1 || true)
    echo "$DROPBEAR_VER" | grep -q "2019.78" || warn "Unexpected Dropbear version: $DROPBEAR_VER"
else
    run_with_progress "Installing Dropbear ($ARCH, distro package)" apt install -y dropbear \
        || { err "Failed to install Dropbear."; exit 1; }
    DROPBEAR_VER=$(dropbear -V 2>&1 || true)
    echo "$DROPBEAR_VER" | grep -qi "dropbear" || warn "Unexpected Dropbear version: $DROPBEAR_VER"
fi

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
run_with_progress "Building dropbearws" go build -ldflags="-s -w" -o /usr/local/bin/dropbearws ./dropbear-ws \
    || { err "Failed to build dropbearws."; exit 1; }
run_with_progress "Building stunnelws" go build -ldflags="-s -w" -o /usr/local/bin/stunnelws ./stunnel-ws \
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
# amd64: the old repo ships an x86-64 binary and there is no apt
# package for it. ARM: no official arm64 build exists, so the gateway
# is built from the open-source BadVPN C code (ambrop72/badvpn) —
# verified working on Oracle Ampere ARM64 (v2.21).
step "Installing BadVPN UDPGW..."
if [[ "$ARCH" == "amd64" ]]; then
    # v2.55: download to a temp file and `install` it into place.
    # `curl -o` directly onto /usr/local/bin/badvpn-udpgw fails with
    # ETXTBSY ("Text file busy", curl error 23) when the gateway is
    # already running from that path on a re-run — the module then
    # aborts before starting dropbear-ws / stunnel-ws. `install`
    # unlinks and recreates the file, so a running binary is never
    # truncated in place. (Same pattern as the Xray module.)
    download "${RELEASE_URL}/badvpn-udpgw" /tmp/badvpn-udpgw \
        || { err "Failed to download BadVPN UDPGW."; exit 1; }
    verify_sha256 /tmp/badvpn-udpgw "badvpn-udpgw" || exit 1
    install -m 755 /tmp/badvpn-udpgw /usr/local/bin/badvpn-udpgw \
        || { err "Failed to install BadVPN UDPGW."; exit 1; }
    rm -f /tmp/badvpn-udpgw
    chmod +x /usr/local/bin/badvpn-udpgw
    cp "$BASE_DIR/sshws/udpgw.service" /etc/systemd/system/udpgw.service
else
    warn "BadVPN UDPGW has no official $ARCH build — building from source (ambrop72/badvpn)..."
    run_with_progress "Installing BadVPN build tools" apt-get install -y cmake build-essential git \
        || { err "Failed to install BadVPN build tools."; exit 1; }
    rm -rf /tmp/badvpn
    git clone --depth 1 https://github.com/ambrop72/badvpn.git /tmp/badvpn \
        || { err "Failed to clone BadVPN source."; exit 1; }
    # v2.48: stream the build output instead of discarding it to
    # /dev/null — a failed ARM build used to leave no trace at all.
    ( cd /tmp/badvpn && mkdir -p build && cd build && \
      cmake -DBUILD_NOTHING_BY_DEFAULT=1 -DBUILD_UDPGW=1 .. && \
      make -j"$(nproc)" ) \
        || { err "Failed to build BadVPN UDPGW."; rm -rf /tmp/badvpn; exit 1; }
    install -m 755 /tmp/badvpn/build/udpgw/badvpn-udpgw /usr/local/bin/badvpn-udpgw \
        || { err "Failed to install BadVPN UDPGW."; rm -rf /tmp/badvpn; exit 1; }
    rm -rf /tmp/badvpn
    cp "$BASE_DIR/sshws/udpgw.service" /etc/systemd/system/udpgw.service
fi

# ---------- UDP Custom (old repo's exact release file) ----------
# amd64: the old repo ships an x86-64 binary. Upstream
# (http-custom/udp-custom) is closed-source and publishes amd64 only.
# ARM: there is no official arm64 build. The arm64 build is a
# third-party one (powermx/udp-custom-arm64) — used here because
# there is no official alternative — BUT it is SHA-256-pinned in
# install/checksums.sha256 (udp-custom-arm64) and verify_sha256
# below refuses to install it on a mismatch, so it is NOT an
# unverified fallback (v3: the stale "unverified" wording is fixed;
# Qwen audit #7 does not apply here — the binary IS verified).
# It was verified working on Oracle Ampere ARM64 (v2.21).
step "Installing UDP Custom..."
if [[ "$ARCH" == "amd64" ]]; then
    # v2.55: download to a temp file and `install` it into place —
    # `curl -o` directly onto the running binary fails with ETXTBSY
    # (curl error 23) on a re-run; see the BadVPN note above.
    download "${RELEASE_URL}/udp-custom-linux-amd64" /tmp/udp-custom \
        || { err "Failed to download UDP Custom."; exit 1; }
    verify_sha256 /tmp/udp-custom "udp-custom-amd64" || exit 1
    install -m 755 /tmp/udp-custom /usr/local/bin/udp-custom \
        || { err "Failed to install UDP Custom."; exit 1; }
    rm -f /tmp/udp-custom
    chmod +x /usr/local/bin/udp-custom
    mkdir -p /etc/udp-custom
    cp "$BASE_DIR/config/udp-custom.json" /etc/udp-custom/config.json
    chmod 644 /etc/udp-custom/config.json
    cp "$BASE_DIR/sshws/udp-custom.service" /etc/systemd/system/udp-custom.service
else
    warn "UDP Custom has no official $ARCH build — using the third-party arm64 build (powermx/udp-custom-arm64, SHA-256-pinned and verified below)..."
    # v2.55: download to a temp file and `install` it into place —
    # `curl -o` directly onto the running binary fails with ETXTBSY
    # (curl error 23) on a re-run, which aborted this whole module
    # (and left dropbear-ws / stunnel-ws stopped) on 2026-12-05.
    download "https://raw.githubusercontent.com/powermx/udp-custom-arm64/main/udp-custom-linux-arm64" /tmp/udp-custom \
        || { err "Failed to download UDP Custom (arm64)."; exit 1; }
    verify_sha256 /tmp/udp-custom "udp-custom-arm64" || exit 1
    install -m 755 /tmp/udp-custom /usr/local/bin/udp-custom \
        || { err "Failed to install UDP Custom (arm64)."; exit 1; }
    rm -f /tmp/udp-custom
    chmod +x /usr/local/bin/udp-custom
    mkdir -p /etc/udp-custom
    cp "$BASE_DIR/config/udp-custom.json" /etc/udp-custom/config.json
    chmod 644 /etc/udp-custom/config.json
    cp "$BASE_DIR/sshws/udp-custom.service" /etc/systemd/system/udp-custom.service
fi

# ---------- permissions (644: services must be able to read them) ----------
# udpgw / udp-custom service files are installed on every arch now
# (amd64 from the old repo, ARM from source / third-party build).
chmod 644 /etc/systemd/system/dropbear.service /etc/systemd/system/dropbear-ws.service \
          /etc/systemd/system/stunnel-ws.service /etc/systemd/system/ws-dropbear.service \
          /etc/systemd/system/ws-stunnel.service
[[ -f /etc/systemd/system/udpgw.service ]] && chmod 644 /etc/systemd/system/udpgw.service
[[ -f /etc/systemd/system/udp-custom.service ]] && chmod 644 /etc/systemd/system/udp-custom.service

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
# Trial accounts (ssh/trialssh.sh) live for 1 hour only: a
# /etc/vpn/users/<user>.trial marker holds the creation epoch (v2.47).
TRIAL_FILE="/etc/vpn/users/$USER.trial"
if [[ -f "$TRIAL_FILE" ]]; then
    TRIAL_START=$(tr -d '[:space:]' < "$TRIAL_FILE" 2>/dev/null)
    if [[ "$TRIAL_START" =~ ^[0-9]+$ ]] && (( $(date +%s) - TRIAL_START > 3600 )); then
        echo ""
        echo "Trial account $USER expired (1-hour trial)."
        echo ""
        sleep 2
        exit 1
    fi
fi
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
# udpgw / udp-custom are installed on every arch now.
SSH_SERVICES=(ssh dropbear dropbear-ws stunnel-ws)
[[ -f /etc/systemd/system/udpgw.service ]] && SSH_SERVICES+=(udpgw)
[[ -f /etc/systemd/system/udp-custom.service ]] && SSH_SERVICES+=(udp-custom)
systemctl daemon-reload
for svc in "${SSH_SERVICES[@]}"; do
    systemctl enable "$svc" >/dev/null 2>&1 || warn "Could not enable $svc."
    systemctl restart "$svc" >/dev/null 2>&1 || warn "Could not start $svc."
done
sleep 2
for svc in "${SSH_SERVICES[@]}"; do
    systemctl is-active --quiet "$svc" || warn "Service $svc is not active."
done
# Verify the listeners — a service can report active while not
# bound (bind failure, missing dep). One retry per service, then
# fail loudly instead of printing ok for a dead SSH path.
# Ports: ssh 22, dropbear 109, dropbear-ws (Go) 2082,
# stunnel-ws (Go) 2096, udpgw 7300, udp-custom 36712.
_SSH_FAILED=""
_chk_listen() { # $1=unit $2=ss flags $3=pattern
    systemctl cat "$1" >/dev/null 2>&1 || return 0
    ss "$2" 2>/dev/null | grep -qE "$3" && return 0
    systemctl restart "$1" >/dev/null 2>&1 || true
    sleep 2
    ss "$2" 2>/dev/null | grep -qE "$3" || _SSH_FAILED="$_SSH_FAILED $1"
}
_chk_listen ssh -tln ':22 '
_chk_listen dropbear -tln ':109 '
# v2.54: match tools/update.sh check_svc (fixed v2.50/v2.47) — the Go
# services bind 0.0.0.0, not loopback, and udpgw listens on TCP, not
# UDP. The old loopback/UDP patterns never matched a healthy server,
# so every fresh install reported SSH + WebSocket as failed.
_chk_listen dropbear-ws -tln ':2082 '
_chk_listen stunnel-ws -tln ':2096 '
_chk_listen udpgw -tln ':7300 '
_chk_listen udp-custom -uln ':36712 '
if [[ -n "$_SSH_FAILED" ]]; then
    warn "These SSH services are not listening after a restart:${_SSH_FAILED} — check 'systemctl status <service>'."
    exit 1
fi

# v2.52: hold the pinned amd64 .deb versions ONLY on amd64. On ARM
# Dropbear comes from the distro (apt), and holding it there blocked
# its security updates.
if [[ "$ARCH" == "amd64" ]]; then
    apt-mark hold dropbear dropbear-bin >/dev/null 2>&1 || true
fi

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
