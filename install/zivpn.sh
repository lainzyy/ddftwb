#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/zivpn.sh
#  Installs UDP ZiVPN (port 5667).
#
#  Download: exactly the old AutoscriptXRAY method —
#  https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/udp-zivpn-linux-amd64
#  (amd64). On ARM the old repo has no build, so the same upstream
#  project (zahidbd2/udp-zivpn) is used: udp-zivpn-linux-arm64
#  (arm64) or udp-zivpn-linux-arm (armv7).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "zivpn" \
    /usr/local/bin/zivpn \
    /etc/zivpn/config.json \
    /etc/zivpn/zivpn.crt \
    /etc/zivpn/zivpn.key \
    /etc/systemd/system/zivpn.service || exit 1

[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}

step "Installing UDP ZiVPN..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."
run_with_progress "Installing ZiVPN dependencies" apt-get install -y wget curl openssl net-tools iptables iptables-persistent || warn "Some ZiVPN dependencies failed to install."

step "Downloading ZiVPN binary..."
# amd64 keeps the old repo's exact release file. The old repo has no
# arm64 build, so on ARM the same upstream project is used instead:
# zahidbd2/udp-zivpn publishes an official udp-zivpn-linux-arm64
# release (the old repo's amd64 binary comes from that project too).
ARCH="$(detect_arch)"
if [[ "$ARCH" == "amd64" ]]; then
    ZIVPN_URL="https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/udp-zivpn-linux-amd64"
elif [[ "$ARCH" == "arm64" ]]; then
    ZIVPN_URL="https://github.com/zahidbd2/udp-zivpn/releases/latest/download/udp-zivpn-linux-arm64"
else
    ZIVPN_URL="https://github.com/zahidbd2/udp-zivpn/releases/latest/download/udp-zivpn-linux-arm"
fi
_ZI_CHECK_MODE=""
[[ "$ARCH" == amd64 ]] || _ZI_CHECK_MODE=soft
download_verified_binary "$ZIVPN_URL" /usr/local/bin/zivpn "zivpn-$ARCH" "$_ZI_CHECK_MODE" ||
    {
        err "Could not download and verify ZiVPN; the previous binary is retained."
        exit 1
    }
chmod +x /usr/local/bin/zivpn || exit 1
[[ -f /usr/local/bin/zivpn ]] || {
    err "ZiVPN binary missing after download."
    exit 1
}

if ss -lunp 2>/dev/null | grep -q ":5667"; then
    err "Port 5667 is already in use."
    exit 1
fi

mkdir -p /etc/zivpn || exit 1
# v2.47: never truncate users.db — it is the SOLE user store, and
# `: > users.db` on a re-run wiped every ZiVPN user. touch only.
systemctl stop zivpn >/dev/null 2>&1 || { systemctl is-active --quiet zivpn && exit 1; }
touch /etc/zivpn/users.db || exit 1
chmod 600 /etc/zivpn/users.db 2>/dev/null || true # v2.48: user DB holds passwords — root-only
# No default test user is created (the old script added "testuser";
# a fresh install starts with an empty user database).

# v2.47: never regenerate the 4096-bit cert on a re-run — only when
# it is missing.
if [[ ! -f /etc/zivpn/zivpn.crt || ! -f /etc/zivpn/zivpn.key ]]; then
    step "Generating ZiVPN certificate..."
    if openssl req -new -newkey rsa:4096 -days 3650 -nodes -x509 \
        -subj "/C=US/ST=State/L=City/O=AutoVPN-Pro/OU=UDP/CN=zivpn" \
        -keyout /etc/zivpn/zivpn.key -out /etc/zivpn/zivpn.crt >/dev/null 2>&1; then
        chmod 600 /etc/zivpn/zivpn.key 2>/dev/null || true # v2.48: private key root-only
    else
        warn "ZiVPN certificate generation failed."
    fi
else
    step "Reusing existing ZiVPN certificate."
fi

# v2.47: rebuild config.json from the existing users.db (never an
# empty auth list on a re-run).
# v2.55 (E1): -f, not -x — after a fresh `git clone` the builder is
# mode 664 (not executable), so -x skipped it and ZiVPN hard-failed.
if [[ -f "$SCRIPT_DIR/udp/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/udp/rebuild-config.sh" --no-restart ||
        {
            err "ZiVPN config rebuild failed."
            exit 1
        }
    # v2.52: the config lists usernames (passwords live in the 600
    # users.db) — keep it root-only like the DB, for consistency.
    chmod 600 /etc/zivpn/config.json 2>/dev/null || true
else
    # v2.52: the old fallback wrote a usernames-only "config" list
    # here, while the real builder writes passwords — that fallback
    # auth list is the wrong schema and would silently break auth.
    # Fail loudly instead of writing a suspect config.
    err "udp/rebuild-config.sh is missing — cannot build /etc/zivpn/config.json. Re-clone the repo (or restore udp/rebuild-config.sh) and re-run this installer."
    exit 1
fi

sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.rmem_max=16777216" >>/etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.wmem_max=16777216" >>/etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

cat >/etc/systemd/system/zivpn.service <<'EOF' || exit 1
# 2026//ddftwb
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
chmod 644 /etc/systemd/system/zivpn.service || exit 1

# Shared rules keep direct TUIC/Juicity/Xray ports outside the ZiVPN
# redirect on a first install, a rerun, and UDP Custom restarts.
configure_udp_gate --zivpn || {
    err "Could not apply the UDP routing rules."
    exit 1
}

enable_service zivpn || exit 1
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound. One retry,
# then fail loudly instead of printing ok for a dead service.
_ZI_OK=0
for _i in 1 2; do
    if ss -uln 2>/dev/null | grep -q ':5667 '; then
        _ZI_OK=1
        break
    fi
    sleep 2
    systemctl restart zivpn >/dev/null 2>&1 || true
done
if ((_ZI_OK == 0)); then
    warn "ZiVPN is not listening on UDP 5667 after 2 attempts — check 'systemctl status zivpn'."
    exit 1
fi
ok "ZiVPN installed. UDP port 5667 | Config: /etc/zivpn/config.json | Users: /etc/zivpn/users.db"
