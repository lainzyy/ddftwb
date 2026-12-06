#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/tuic.sh
#  Installs TUIC (QUIC/UDP proxy) on UDP port 9443.
#
#  TUIC v5 is a QUIC-based proxy (like Hysteria2/Juicity)
#  with UUID + password auth. It is implemented as a
#  sing-box inbound — sing-box is already installed for
#  AnyTLS, so TUIC is just another inbound in the same
#  /etc/sing-box/config.json (one binary, one service, one
#  TLS cert). The shared builder anytls/rebuild-config.sh
#  writes BOTH inbounds; tuic/rebuild-config.sh is a thin
#  wrapper around it. Do NOT run a second sing-box instance.
#
#  TUIC listens directly on UDP 9443 (HAProxy is TCP-only).
#  It reuses the Let's Encrypt cert at /etc/xray/cert.crt +
#  /etc/xray/private.key. Auth is per-user UUID + password,
#  managed by tuic/rebuild-config.sh from
#  /etc/sing-box/tuic-users.db.
#
#  CRITICAL iptables note: UDP 9443 falls inside the
#  udp-custom catch-all DNAT (UDP 1:7299 and 7301:65535),
#  so an ACCEPT rule for UDP 9443 must sit BEFORE the DNAT
#  in PREROUTING — the same bug already found live with
#  Hysteria2 443 / ZiVPN 5667 / WireGuard 51820 / OpenVPN
#  1194 (v2.21) and Juicity 8443 (v2.30).
#
#  Binary: SagerNet/sing-box releases (v1.14.7+), official
#  tarballs (amd64/arm64/armv7). Installed by install/anytls.sh
#  if AnyTLS is present; this script installs it if missing.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

step "Installing TUIC (sing-box inbound)..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

# v2.48: remember whether sing-box was running before stopping
# it, so a failure further down can bring it back up instead of
# leaving a working AnyTLS/TUIC install dark.
_SB_WAS_ACTIVE=0
systemctl is-active --quiet sing-box 2>/dev/null && _SB_WAS_ACTIVE=1
systemctl stop sing-box >/dev/null 2>&1 || true
# _sb_restore — restart sing-box if it was running before this
# installer stopped it. Called on every failure path below.
_sb_restore() { (( _SB_WAS_ACTIVE == 1 )) && systemctl start sing-box >/dev/null 2>&1 || true; }

# --- sing-box binary (install only if missing) ---
if ! command -v sing-box >/dev/null 2>&1; then
    step "Downloading sing-box..."
    ARCH="$(detect_arch)"
    case "$ARCH" in
        amd64) SB_ARCH="amd64" ;;
        arm64) SB_ARCH="arm64" ;;
        *)     SB_ARCH="armv7" ;;
    esac
    # Pinned sing-box version (v2.52): versioned URL so the SHA-256 in
    # install/checksums.sha256 is stable — the old API "latest" lookup
    # could not be pinned. Bump SB_VER + the hashes together.
    SB_VER="1.14.7"
    SB_TGZ="/tmp/sing-box-$SB_VER-linux-$SB_ARCH.tar.gz"
    download "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-linux-$SB_ARCH.tar.gz" "$SB_TGZ" \
        || { err "Failed to download sing-box $SB_VER."; _sb_restore; exit 1; }
    # Versioned URL (v2.52): verify_sha256 fails loudly on a mismatch.
    verify_sha256 "$SB_TGZ" "sing-box-$SB_ARCH" || { _sb_restore; exit 1; }
    tar -xzf "$SB_TGZ" -C /tmp 2>/dev/null || { err "Failed to extract sing-box."; _sb_restore; exit 1; }
    install -m 755 "/tmp/sing-box-$SB_VER-linux-$SB_ARCH/sing-box" /usr/local/bin/sing-box \
        || { err "Failed to install the sing-box binary."; _sb_restore; exit 1; }
    rm -rf "$SB_TGZ" "/tmp/sing-box-$SB_VER-linux-$SB_ARCH"
    cat > /etc/systemd/system/sing-box.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=sing-box (AnyTLS + TUIC server)
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/sing-box
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    chmod 644 /etc/systemd/system/sing-box.service
fi

if ss -ulnp 2>/dev/null | grep -q ":9443 "; then
    warn "Something already listens on UDP 9443 — TUIC may fail to bind."
fi

mkdir -p /etc/sing-box /etc/vpn
touch /etc/sing-box/tuic-users.db
touch /etc/vpn/tuic-installed  # v2.48: marker so the shared sing-box builder knows TUIC is installed
chmod 600 /etc/sing-box/tuic-users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# No default user is created; a fresh install starts empty.

# UDP buffer tuning (QUIC needs large buffers; same as Hysteria2).
sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
grep -q "net.core.rmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
grep -q "net.core.wmem_max" /etc/sysctl.conf 2>/dev/null || \
    echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# Write the config (AnyTLS + TUIC inbounds) via the shared builder.
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
if [[ -f "$SCRIPT_DIR/anytls/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/anytls/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal config."
elif [[ -f "$SCRIPT_DIR/tuic/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/tuic/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed."
fi
# Fallback: if the config is still missing, write a minimal one
# directly so the service can start. A fresh install has zero
# users, which is valid — the service runs and users are added
# later (each add regenerates the config).
if [[ ! -f /etc/sing-box/config.json ]]; then
    cat > /etc/sing-box/config.json <<'EOF'
{
  "inbounds": [
    {
      "type": "tuic",
      "tag": "tuic-in",
      "listen": "0.0.0.0",
      "listen_port": 9443,
      "users": [],
      "congestion_control": "bbr",
      "auth_timeout": "3s",
      "zero_rtt_handshake": false,
      "heartbeat": "10s",
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "/etc/xray/cert.crt",
        "key_path": "/etc/xray/private.key"
      }
    }
  ]
}
EOF
    chmod 600 /etc/sing-box/config.json
    # v2.48: the fallback used to write a TUIC-only config, wiping
    # the AnyTLS inbound on a TUIC re-install. If AnyTLS is
    # installed, re-add its inbound via the shared builder.
    if [[ -f /etc/vpn/anytls.conf ]] && [[ -f "$SCRIPT_DIR/anytls/rebuild-config.sh" ]]; then
        bash "$SCRIPT_DIR/anytls/rebuild-config.sh" 2>/dev/null || true
    fi
fi

# v2.55 (E1): the config may already exist (written by AnyTLS) but
# lack the TUIC inbound — the shared builder above is the normal
# path, but if it was skipped or failed the inbound is silently
# missing and TUIC never listens on UDP 9443. Merge it in with
# jq (same inbound shape the builder writes, users from
# tuic-users.db); if the inbound is already there, do nothing.
# The AnyTLS inbound is left untouched.
if [[ -f /etc/sing-box/config.json ]] && ! jq -e 'any(.inbounds[]?; .tag == "tuic-in")' /etc/sing-box/config.json >/dev/null 2>&1; then
    if ! command -v jq >/dev/null 2>&1; then
        warn "jq is missing — cannot add the TUIC inbound to /etc/sing-box/config.json."
    elif ! jq -e . /etc/sing-box/config.json >/dev/null 2>&1; then
        warn "/etc/sing-box/config.json is not valid JSON — cannot add the TUIC inbound."
    else
        _tuic_users=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], uuid: .[1], password: .[2]}]' /etc/sing-box/tuic-users.db 2>/dev/null || echo "[]")
        _tuic_inbound=$(jq -n --argjson tuic_users "$_tuic_users" '{
          type: "tuic",
          tag: "tuic-in",
          listen: "0.0.0.0",
          listen_port: 9443,
          users: $tuic_users,
          congestion_control: "bbr",
          auth_timeout: "3s",
          zero_rtt_handshake: false,
          heartbeat: "10s",
          tls: {
            enabled: true,
            alpn: ["h3"],
            certificate_path: "/etc/xray/cert.crt",
            key_path: "/etc/xray/private.key"
          }
        }')
        _tuic_tmp=$(mktemp /etc/sing-box/.tuic-merge.XXXXXX 2>/dev/null) || _tuic_tmp=""
        if [[ -n "$_tuic_tmp" ]] && jq --argjson tuic_inbound "$_tuic_inbound" '.inbounds += [$tuic_inbound]' /etc/sing-box/config.json > "$_tuic_tmp" 2>/dev/null; then
            chmod 600 "$_tuic_tmp" && mv -f "$_tuic_tmp" /etc/sing-box/config.json
        else
            rm -f "$_tuic_tmp" 2>/dev/null || true
            warn "Could not merge the TUIC inbound into /etc/sing-box/config.json — TUIC will not listen on UDP 9443."
        fi
    fi
fi

# Protect UDP 9443 from the udp-custom catch-all DNAT: port 9443
# falls inside the DNAT range (7301:65535), so without this ACCEPT
# a direct TUIC connection would be DNATed to udp-custom (36712)
# and never reach sing-box. ACCEPT stops PREROUTING here, so the
# packet goes to sing-box untouched. (Same pattern as v2.21 for
# 5667/51820/1194 and v2.25/v2.30 for Hysteria2 443 / Juicity 8443.)
iptables -t nat -D PREROUTING -p udp --dport 9443 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 9443 -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 9443 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# TUIC needs the Let's Encrypt cert (sing-box certificate_path /
# key_path point at /etc/xray/cert.crt + /etc/xray/private.key).
# If LE issuance failed, sing-box would fail to start while the
# module printed ok — same class as the stunnel bug (v2.45).
# Verify the cert exists before starting, and the config +
# UDP 9443 listener after.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — TUIC (sing-box) cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    _sb_restore; exit 1
fi

enable_service sing-box \
    || { err "sing-box (TUIC) failed to start."; _sb_restore; exit 1; }
# Verify the config is valid and the TUIC inbound is listening
# on UDP 9443. Retry a few times, then fail loudly instead of
# printing ok for a dead service.
_TU_OK=0
for _i in 1 2 3; do
    if /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1 \
        && ss -uln 2>/dev/null | grep -q ':9443 '; then _TU_OK=1; break; fi
    sleep 2
    systemctl restart sing-box >/dev/null 2>&1 || true
done
if (( _TU_OK == 0 )); then
    warn "TUIC (sing-box) is not listening on UDP 9443 after 3 attempts — check 'systemctl status sing-box' and 'sing-box check -c /etc/sing-box/config.json'."
    _sb_restore; exit 1
fi
SB_VER_ACTUAL=$(/usr/local/bin/sing-box version 2>/dev/null | head -n1 || echo "unknown")
ok "TUIC installed ($SB_VER_ACTUAL). UDP port 9443 | Config: /etc/sing-box/config.json | Users: /etc/sing-box/tuic-users.db"
