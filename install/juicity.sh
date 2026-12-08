#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/juicity.sh
#  Installs Juicity (QUIC/UDP proxy) on UDP port 8443.
#
#  Juicity is a QUIC-based proxy protocol, similar to
#  Hysteria2 but simpler and lighter. It is UDP-only, so it
#  does NOT conflict with HAProxy or nginx on TCP 443 — it
#  uses its own UDP port 8443 (Hysteria2 already occupies
#  UDP 443). It reuses the Let's Encrypt certificate at
#  /etc/xray/cert.crt + /etc/xray/private.key (the service
#  runs as root, so the root-only key is readable). Auth is
#  per-user UUID + password, managed by
#  juicity/rebuild-config.sh from /etc/juicity/users.db.
#
#  NOTE: upstream Juicity is dormant (latest v0.5.0, June
#  2025, no commits since). The binary still works, but do
#  not expect upstream fixes. Pin to v0.5.0.
#
#  CRITICAL iptables note: UDP 8443 falls inside the
#  udp-custom catch-all DNAT (UDP 1:7299 and 7301:65535),
#  so an ACCEPT rule for UDP 8443 must sit BEFORE the DNAT
#  in PREROUTING — the same bug already found live with
#  Hysteria2 443 / ZiVPN 5667 / WireGuard 51820 / OpenVPN
#  1194 (v2.21).
#
#  Binary: juicity/juicity releases (v0.5.0), official
#  zips juicity-linux-amd64 / -arm64 / -armv7.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "juicity-server" \
    /usr/local/bin/juicity-server \
    /etc/juicity/server.json \
    /etc/systemd/system/juicity-server.service || exit 1

[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}

step "Installing Juicity..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

step "Downloading Juicity binary..."
ARCH="$(detect_arch)"
JU_VER="0.5.0"
if [[ "$ARCH" == "amd64" ]]; then
    JU_ZIP="juicity-linux-x86_64.zip"
elif [[ "$ARCH" == "arm64" ]]; then
    JU_ZIP="juicity-linux-arm64.zip"
else
    JU_ZIP="juicity-linux-armv7.zip"
fi
JU_URL="https://github.com/juicity/juicity/releases/download/v${JU_VER}/${JU_ZIP}"
TMPD="$(mktemp -d)"
download "$JU_URL" "$TMPD/juicity.zip" ||
    {
        err "Failed to download the Juicity binary."
        rm -rf "$TMPD"
        exit 1
    }
verify_sha256 "$TMPD/juicity.zip" "juicity-$ARCH" ||
    {
        err "Juicity binary failed SHA-256 verification."
        rm -rf "$TMPD"
        exit 1
    }
(cd "$TMPD" && unzip -o -q juicity.zip juicity-server) ||
    {
        err "Failed to extract the Juicity binary."
        rm -rf "$TMPD"
        exit 1
    }
install_binary "$TMPD/juicity-server" /usr/local/bin/juicity-server || exit 1
rm -rf "$TMPD"
[[ -f /usr/local/bin/juicity-server ]] || {
    err "Juicity binary missing after download."
    exit 1
}
JU_VER_OUT=$(/usr/local/bin/juicity-server --version 2>/dev/null | head -n1 || echo "unknown")

if ss -ulnp 2>/dev/null | grep -q ":8443 "; then
    warn "Something already listens on UDP 8443 — Juicity may fail to bind."
fi

mkdir -p /etc/juicity || exit 1
systemctl stop juicity-server >/dev/null 2>&1 || { systemctl is-active --quiet juicity-server && exit 1; }
touch /etc/juicity/users.db || exit 1
chmod 600 /etc/juicity/users.db 2>/dev/null || true # v2.48: user DB holds passwords — root-only
# No default user is created; a fresh install starts empty.

# UDP buffer tuning (QUIC needs large buffers; same as Hysteria2).
sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.rmem_max=16777216" >>/etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.wmem_max=16777216" >>/etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Write the base config (users are filled in by rebuild-config.sh).
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
if [[ -f "$SCRIPT_DIR/juicity/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/juicity/rebuild-config.sh" --no-restart ||
        {
            err "juicity config rebuild failed; previous installation will be restored."
            exit 1
        }
fi
# Fallback: if the config is still missing (rebuild script absent or
# failed), write a minimal one directly so the service can start.
# Juicity starts and listens with an empty users map (nobody can
# authenticate until a user is added), so an empty map is valid.
if [[ ! -f /etc/juicity/server.json ]]; then
    cat >/etc/juicity/server.json <<'EOF' || exit 1
{
  "listen": ":8443",
  "users": {},
  "certificate": "/etc/xray/cert.crt",
  "private_key": "/etc/xray/private.key",
  "congestion_control": "bbr",
  "log_level": "info"
}
EOF
    chmod 600 /etc/juicity/server.json || exit 1
fi

cat >/etc/systemd/system/juicity-server.service <<'EOF' || exit 1
# 2026//ddftwb
[Unit]
Description=juicity-server Service
Documentation=https://github.com/juicity/juicity
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/juicity-server run -c /etc/juicity/server.json --disable-timestamp
Restart=on-failure
LimitNPROC=512
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/juicity-server.service || exit 1

# Protect UDP 8443 from the udp-custom catch-all DNAT: port 8443
# falls inside the DNAT range (7301:65535), so without this ACCEPT
# a direct Juicity connection would be DNATed to udp-custom (36712)
# and never reach juicity. ACCEPT stops PREROUTING here, so the
# packet goes to juicity untouched. (Same pattern as v2.21 for
# 5667/51820/1194 and v2.25 for Hysteria2 443.)
iptables -t nat -D PREROUTING -p udp --dport 8443 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 8443 -j ACCEPT 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 8443 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# Juicity needs the Let's Encrypt cert (the config references
# /etc/xray/cert.crt + /etc/xray/private.key). Verify the cert exists
# before starting, and the UDP 8443 listener after — same pattern as
# hysteria.sh (v2.47). The old code ignored enable_service's rc and
# printed ok unconditionally.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — Juicity cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    exit 1
fi
enable_service juicity-server || {
    err "Juicity service failed to start."
    exit 1
}
_JU_OK=0
for _i in 1 2 3; do
    if ss -uln 2>/dev/null | grep -q ':8443 '; then
        _JU_OK=1
        break
    fi
    sleep 2
    systemctl restart juicity-server >/dev/null 2>&1 || true
done
if ((_JU_OK == 0)); then
    err "Juicity is not listening on UDP 8443 after 3 attempts — check 'systemctl status juicity-server'."
    exit 1
fi
ok "Juicity installed ($JU_VER_OUT). UDP port 8443 | Config: /etc/juicity/server.json | Users: /etc/juicity/users.db"
