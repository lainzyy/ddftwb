#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/hysteria1.sh
#  Installs Hysteria 1 (QUIC/UDP proxy, apernet/hysteria v1.3.5)
#  on UDP port 2005, with Salamander obfuscation.
#
#  Hysteria 1 is a SEPARATE protocol from Hysteria2 (which lives
#  on UDP 443) — different binary, different config, different
#  service. Do not confuse the two: this module installs the v1
#  binary as /usr/local/bin/hysteria1 and the service
#  hysteria1-server, so it can never clobber the Hysteria2
#  binary (/usr/local/bin/hysteria) or its config.
#
#  How v1 differs from v2 (verified against the v1.3.5 source and
#  by running the real binary locally, 2026-12-07):
#  - Config is JSON (JSON5), NOT YAML. A YAML file makes the
#    binary panic in its JSON parser — always write JSON.
#  - TLS is top-level "cert"/"key" strings, NOT a tls: object.
#  - "obfs" is a plain STRING (the Salamander password). A
#    non-empty value enables Salamander obfuscation — the same
#    camouflage ZiVPN uses (Salamander scrambles every packet
#    into seemingly random bytes). There is no obfs object.
#  - Auth has NO per-user userpass mode. Modes are "none",
#    "passwords" (a LIST of valid passwords — every user gets
#    their own password, the list is the union) and "external".
#    The server never sees usernames; the username lives only
#    in /etc/hysteria1/users.db and in the link's #fragment.
#  - An empty password list does NOT stop the server (unlike
#    v2's empty userpass map) — a fresh install with zero users
#    runs fine and simply rejects every login until a user is
#    added. No placeholder user is needed.
#  - There is no --test flag: config validation is "restart and
#    check the UDP listener" (rebuild-config.sh does that and
#    restores the backup config on failure).
#  - The binary has no "version" subcommand; --help prints the
#    version banner (v1.3.5).
#
#  CRITICAL iptables note: the udp-custom catch-all DNAT
#  (UDP 1:7299 -> 36712) swallows UDP 2005, so an ACCEPT rule
#  for UDP 2005 must sit BEFORE the DNAT in PREROUTING — the
#  same bug already found live with ZiVPN 5667 / WireGuard
#  51820 / OpenVPN 1194 / Hysteria2 443 (v2.21).
#
#  Binary: apernet/hysteria v1.3.5 (repo moved to
#  HyNetworks/hysteria; the v1.3.5 release is the last v1
#  release, 2023-06-12). Official release assets
#  hysteria-linux-amd64 / -arm64 / -arm, SHA-256 pinned in
#  install/checksums.sha256 and verified 2026-12-07 against
#  both the upstream-published hashes.txt AND the downloaded
#  binaries (all three match).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "hysteria1-server" \
    /usr/local/bin/hysteria1 \
    /etc/hysteria1/config.json \
    /etc/hysteria1/obfs.secret \
    /etc/systemd/system/hysteria1-server.service || exit 1

[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}

step "Installing Hysteria1 (obfs)..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

step "Downloading Hysteria1 binary..."
ARCH="$(detect_arch)"
# Pinned Hysteria 1 version: v1.3.5 is the last v1 release
# (2023-06-12). Versioned URL so the SHA-256 in
# install/checksums.sha256 is stable. Bump HY1_VER + the
# hashes together. NOTE: the "arm" asset is the 32-bit ARM
# build (armv7); there is no separate armv7 asset name.
HY1_VER="1.3.5"
HY1_BASE="https://github.com/HyNetworks/hysteria/releases/download/v${HY1_VER}"
if [[ "$ARCH" == "amd64" ]]; then
    HY1_URL="$HY1_BASE/hysteria-linux-amd64"
elif [[ "$ARCH" == "arm64" ]]; then
    HY1_URL="$HY1_BASE/hysteria-linux-arm64"
else
    HY1_URL="$HY1_BASE/hysteria-linux-arm"
fi
download_verified_binary "$HY1_URL" /usr/local/bin/hysteria1 "hysteria1-$ARCH" ||
    {
        err "Could not download and verify hysteria1; the previous binary is retained."
        exit 1
    }
chmod +x /usr/local/bin/hysteria1 || exit 1
[[ -f /usr/local/bin/hysteria1 ]] || {
    err "Hysteria1 binary missing after download."
    exit 1
}
# v1 has no "version" subcommand — the version is in the --help banner.
HY1_VER_OUT=$(/usr/local/bin/hysteria1 --help 2>/dev/null | grep -m1 "Version:" | awk '{print $2}' || echo "unknown")

if ss -ulnp 2>/dev/null | grep -q ":2005 "; then
    warn "Something already listens on UDP 2005 — Hysteria1 may fail to bind."
fi

mkdir -p /etc/hysteria1 || exit 1
systemctl stop hysteria1-server >/dev/null 2>&1 || { systemctl is-active --quiet hysteria1-server && exit 1; }
touch /etc/hysteria1/users.db || exit 1
chmod 600 /etc/hysteria1/users.db 2>/dev/null || true # user DB holds passwords — root-only
# No default user is created; a fresh install starts empty (v1 runs
# fine with an empty password list — see the header note).

# Salamander obfuscation password (v1 "obfs" is a plain string).
# Generated ONCE and stored root-only (600); the rebuild script
# reads it, it is never regenerated (regenerating would break
# every client at once) and it is shown to the admin only in the
# account display / link, never in the menu or logs.
OBFS_FILE="/etc/hysteria1/obfs.secret"
if [[ ! -s "$OBFS_FILE" ]]; then
    tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32 >"$OBFS_FILE" 2>/dev/null || true
    chmod 600 "$OBFS_FILE" 2>/dev/null || true
fi

# UDP buffer tuning (QUIC needs large buffers; same as Hysteria2/ZiVPN).
sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.rmem_max=16777216" >>/etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null ||
    echo "net.core.wmem_max=16777216" >>/etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Write the base config (users are filled in by rebuild-config.sh).
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
[[ -f "$SCRIPT_DIR/hysteria1/rebuild-config.sh" ]] || {
    err "Config builder is missing."
    exit 1
}
if [[ -f "$SCRIPT_DIR/hysteria1/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/hysteria1/rebuild-config.sh" --no-restart ||
        {
            err "hysteria1 config rebuild failed; previous installation will be restored."
            exit 1
        }
fi
# Fallback: if the config is still missing (rebuild script absent or
# failed), write a minimal one directly so the service can start.
# A fresh install has zero users, which is valid for v1 — the
# password list is empty and the service runs (no placeholder user
# is needed; v1 does not refuse an empty list). The obfs password
# comes from the secret file above.
if [[ ! -f /etc/hysteria1/config.json ]]; then
    _obfs=$(cat "$OBFS_FILE" 2>/dev/null | tr -d '[:space:]')
    [[ -n "$_obfs" ]] || _obfs=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)
    {
        echo "{"
        echo "  \"listen\": \":2005\","
        echo "  \"protocol\": \"udp\","
        echo "  \"cert\": \"/etc/xray/cert.crt\","
        echo "  \"key\": \"/etc/xray/private.key\","
        echo "  \"up_mbps\": 1000,"
        echo "  \"down_mbps\": 1000,"
        echo "  \"alpn\": \"hysteria\","
        echo "  \"obfs\": \"$_obfs\","
        echo "  \"auth\": { \"mode\": \"passwords\", \"config\": [] }"
        echo "}"
    } >/etc/hysteria1/config.json
    chmod 600 /etc/hysteria1/config.json || exit 1
fi

cat >/etc/systemd/system/hysteria1-server.service <<'EOF' || exit 1
# 2026//ddftwb
[Unit]
Description=Hysteria1 VPN Server (obfs)
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/hysteria1
ExecStart=/usr/local/bin/hysteria1 --log-level info server -c /etc/hysteria1/config.json
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/hysteria1-server.service || exit 1

# Protect UDP 2005 from the udp-custom catch-all DNAT: port 2005 falls
# inside the DNAT range (1:7299), so without this ACCEPT a direct
# Hysteria1 connection would be DNATed to udp-custom (36712) and
# never reach hysteria1. ACCEPT stops PREROUTING here, so the packet
# goes to hysteria1 untouched. (Same pattern as v2.21 for 5667/51820/1194/443.)
iptables -t nat -D PREROUTING -p udp --dport 2005 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 2005 -j ACCEPT 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 2005 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# Hysteria1 needs the Let's Encrypt cert (the config references
# /etc/xray/cert.crt + /etc/xray/private.key). If LE issuance
# failed, the service would fail to start while the module
# printed ok — same class as the stunnel bug (v2.45). Verify
# the cert exists before starting, and the UDP 2005 listener
# after.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — Hysteria1 cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    exit 1
fi

enable_service hysteria1-server || exit 1
# Verify the listener — the service can report active while not
# bound (missing cert, bind failure). verify_listener polls
# without restarting (a restart mid-startup re-opens the
# unbound window — the v2.54 E7/E8 lesson); one restart only
# after the full wait, then a short poll.
if ! verify_listener udp "" 2005 30; then
    systemctl restart hysteria1-server >/dev/null 2>&1 || true
    if ! verify_listener udp "" 2005 10; then
        warn "Hysteria1 is not listening on UDP 2005 after restart — check 'systemctl status hysteria1-server'."
        exit 1
    fi
fi
ok "Hysteria1 installed ($HY1_VER_OUT). UDP port 2005 (obfs) | Config: /etc/hysteria1/config.json | Users: /etc/hysteria1/users.db"
