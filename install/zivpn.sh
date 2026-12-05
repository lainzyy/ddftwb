#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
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

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

step "Installing UDP ZiVPN..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."
# v2.54: do NOT install ufw here — ufw Breaks iptables-persistent
# and apt refuses the pair ("held broken packages", found live on a
# fresh ARM64 install). The script never uses ufw; iptables is the
# firewall. iptables-persistent alone installs cleanly.
run_with_progress "Installing ZiVPN dependencies" apt-get install -y wget curl openssl net-tools iptables-persistent || warn "Some ZiVPN dependencies failed to install."

systemctl stop zivpn >/dev/null 2>&1 || true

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
# v2.55: download to a temp file and `install` it into place.
# `curl -o` directly onto /usr/local/bin/zivpn fails with ETXTBSY
# (curl error 23, "Text file busy") when ZiVPN is already running
# from that path on a re-run — the same failure that aborted the SSH
# module on 2026-12-05. `install` unlinks and recreates the file, so
# a running binary is never truncated in place.
download "$ZIVPN_URL" /tmp/zivpn \
    || { err "Failed to download the ZiVPN binary."; exit 1; }
verify_sha256 /tmp/zivpn "zivpn-$ARCH" || exit 1
install -m 755 /tmp/zivpn /usr/local/bin/zivpn \
    || { err "Failed to install the ZiVPN binary."; exit 1; }
rm -f /tmp/zivpn
chmod +x /usr/local/bin/zivpn
[[ -f /usr/local/bin/zivpn ]] || { err "ZiVPN binary missing after download."; exit 1; }

if ss -lunp 2>/dev/null | grep -q ":5667"; then
    err "Port 5667 is already in use."
    exit 1
fi

mkdir -p /etc/zivpn
# v2.47: never truncate users.db — it is the SOLE user store, and
# `: > users.db` on a re-run wiped every ZiVPN user. touch only.
touch /etc/zivpn/users.db
chmod 600 /etc/zivpn/users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# No default test user is created (the old script added "testuser";
# a fresh install starts with an empty user database).

# v2.47: never regenerate the 4096-bit cert on a re-run — only when
# it is missing.
if [[ ! -f /etc/zivpn/zivpn.crt || ! -f /etc/zivpn/zivpn.key ]]; then
    step "Generating ZiVPN certificate..."
    if openssl req -new -newkey rsa:4096 -days 3650 -nodes -x509 \
        -subj "/C=US/ST=State/L=City/O=AutoVPN-Pro/OU=UDP/CN=zivpn" \
        -keyout /etc/zivpn/zivpn.key -out /etc/zivpn/zivpn.crt >/dev/null 2>&1; then
        chmod 600 /etc/zivpn/zivpn.key 2>/dev/null || true  # v2.48: private key root-only
    else
        warn "ZiVPN certificate generation failed."
    fi
else
    step "Reusing existing ZiVPN certificate."
fi

# v2.56: the systemd unit MUST exist before rebuild-config.sh runs —
# rebuild-config.sh does `systemctl restart zivpn`, and on a fresh
# install that failed with "Unit zivpn.service not found" because the
# unit was only written AFTER the rebuild (so every fresh install
# reported "ZiVPN config rebuild failed" even though the binary and
# config were fine). The unit is written here, before the rebuild.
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
systemctl daemon-reload >/dev/null 2>&1 || true

# v2.47: rebuild config.json from the existing users.db (never an
# empty auth list on a re-run).
if [[ -f "$SCRIPT_DIR/udp/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/udp/rebuild-config.sh" 2>/dev/null \
        || warn "ZiVPN config rebuild failed."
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
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Redirect the UDP game/VPN port range to ZiVPN (as the old script does).
# Insert at the TOP of PREROUTING (-I 1), never append: udp-custom
# installs a catch-all DNAT (all UDP -> 36712) and iptables uses the
# first match, so an appended rule would never fire — ZiVPN traffic
# would be swallowed by udp-custom instead.
iptables -t nat -D PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 2>/dev/null || true
# Protect ZiVPN's own port from the udp-custom catch-all DNAT: port
# 5667 falls inside the DNAT range (1:7299), so without this ACCEPT
# a direct ZiVPN connection on 5667 would be DNATed to udp-custom
# (36712) and never reach zivpn. ACCEPT stops PREROUTING here, so
# the packet goes to zivpn untouched. (v2.21, found live on Oracle.)
iptables -t nat -D PREROUTING -p udp --dport 5667 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 5667 -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 5667 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

enable_service zivpn
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound.
# v2.56: poll WITHOUT restarting in between. The old check restarted
# zivpn on every failed attempt, and each restart kills the listening
# process and opens a window where nothing is bound — so the check
# could see "not listening" twice in a row on a healthy service that
# just needed a few seconds to bind. Now: poll 5 times (10s), restart
# only once if still not listening, then poll twice more.
_ZI_OK=0
for _i in 1 2 3 4 5; do
    if ss -uln 2>/dev/null | grep -q ':5667 '; then _ZI_OK=1; break; fi
    sleep 2
done
if (( _ZI_OK == 0 )); then
    systemctl restart zivpn >/dev/null 2>&1 || true
    sleep 3
    for _i in 1 2; do
        if ss -uln 2>/dev/null | grep -q ':5667 '; then _ZI_OK=1; break; fi
        sleep 2
    done
fi
if (( _ZI_OK == 0 )); then
    warn "ZiVPN is not listening on UDP 5667 after 2 attempts — check 'systemctl status zivpn'."
    exit 1
fi
ok "ZiVPN installed. UDP port 5667 | Config: /etc/zivpn/config.json | Users: /etc/zivpn/users.db"
