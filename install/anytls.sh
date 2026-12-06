#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/anytls.sh
#  Installs AnyTLS (TLS-based proxy) on TCP port 443, behind
#  HAProxy, on a dedicated subdomain SNI.
#
#  Why a subdomain: HAProxy routes port 443 by SNI (+ALPN). An
#  AnyTLS client sends NO ALPN and only an SNI, so with SNI
#  facebook.com it is byte-for-byte indistinguishable from raw
#  SSH-over-TLS — HAProxy would send it to Dropbear and it would
#  fail. A dedicated subdomain (anytls.<domain>) gives HAProxy a
#  unique SNI to route on, before the other rules. The client
#  connects with SNI anytls.<domain>; the traffic uses main data,
#  not a Facebook-only bundle.
#
#  Server: sing-box (SagerNet) — the only AnyTLS server with
#  multi-user support and full TLS config. Xray-core does NOT
#  include AnyTLS (only patched forks), and the anytls-go
#  reference binary is self-signed-only + single password.
#  sing-box publishes official linux amd64/arm64 tarballs.
#
#  Certificate: the Let's Encrypt cert is expanded to cover the
#  subdomain (acme.sh --issue with both domains, installed to the
#  same /etc/xray/cert.crt + /etc/xray/private.key Xray uses).
#  The subdomain's DNS A record must already point at this server
#  (HTTP-01 validation via the nginx webroot).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || cat /root/domain 2>/dev/null || echo "")
[[ -n "$DOMAIN" ]] || { err "Main domain not found (/etc/xray/domain). Install Xray first."; exit 1; }
echo ""
echo "AnyTLS needs its own subdomain (a DNS A record pointing at"
echo "this server), so HAProxy can route it on port 443."
ANYTLS_DOMAIN=""
# v2.54: on a retry / re-run reuse the saved subdomain instead of asking again.
if [[ -s /etc/vpn/anytls.conf ]]; then
    ANYTLS_DOMAIN="$(grep -oP '^ANYTLS_DOMAIN=\K.+' /etc/vpn/anytls.conf 2>/dev/null | tr -d '[:space:]')"
fi
if [[ -z "$ANYTLS_DOMAIN" && "${AUTOVPN_RETRY:-0}" != "1" ]]; then
    read -rp "AnyTLS domain [anytls.$DOMAIN]: " ANYTLS_DOMAIN || true  # v2.48: EOF on a non-TTY must not abort (set -u)
fi
ANYTLS_DOMAIN="$(normalize_domain "${ANYTLS_DOMAIN:-}")"
[[ -z "$ANYTLS_DOMAIN" ]] && ANYTLS_DOMAIN="anytls.$DOMAIN"

step "Installing AnyTLS (sing-box) on $ANYTLS_DOMAIN..."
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

# --- Expand the Let's Encrypt cert to cover the subdomain ---
if [[ -f /etc/xray/cert.crt ]] && openssl x509 -in /etc/xray/cert.crt -noout -text 2>/dev/null | grep -q "DNS:$ANYTLS_DOMAIN"; then
    echo "Certificate already covers $ANYTLS_DOMAIN."
else
    step "Issuing a certificate for $ANYTLS_DOMAIN..."
    # v2.54: the subdomain needs its own DNS A record. Without it validation
    # can only fail (and used to take the whole AnyTLS/TUIC install with it).
    if ! domain_dns_check "$ANYTLS_DOMAIN"; then
        warn "No valid DNS record for $ANYTLS_DOMAIN yet — AnyTLS will start with the main-domain certificate (clients must use SNI $DOMAIN or allow insecure). Add the A record and re-run install/anytls.sh to get a matching certificate."
        _ANYTLS_NO_SUBCERT=1
    elif [[ -x ~/.acme.sh/acme.sh ]]; then
        ~/.acme.sh/acme.sh --issue -d "$DOMAIN" -d "$ANYTLS_DOMAIN" --webroot /var/www/html --ecc \
            2>/dev/null || warn "Certificate issue failed — AnyTLS will fall back to the main-domain cert (SNI mismatch)."
        ~/.acme.sh/acme.sh --install-cert -d "$DOMAIN" --ecc \
            --key-file /etc/xray/private.key \
            --fullchain-file /etc/xray/cert.crt \
            --reloadcmd "systemctl reload nginx 2>/dev/null; systemctl restart xray 2>/dev/null" \
            2>/dev/null || warn "Certificate install failed."
    else
        warn "acme.sh not found — cannot expand the certificate. Install Xray first."
    fi
fi

# --- Download sing-box (latest release, amd64/arm64/armv7) ---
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
SB_VER_ACTUAL=$(/usr/local/bin/sing-box version 2>/dev/null | head -n1 || echo "unknown")

mkdir -p /etc/sing-box
touch /etc/sing-box/users.db
chmod 600 /etc/sing-box/users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# Remember the subdomain so HAProxy regen() can route it.
mkdir -p /etc/vpn
printf 'ANYTLS_DOMAIN=%s\n' "$ANYTLS_DOMAIN" > /etc/vpn/anytls.conf
chmod 600 /etc/vpn/anytls.conf

# Write the sing-box config (users filled in by rebuild-config.sh).
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
if [[ -f "$SCRIPT_DIR/anytls/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/anytls/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal config."
fi
# Fallback: if the config is still missing (rebuild script absent or
# failed), write a minimal one directly so the service can start.
# A fresh install has zero users, which is valid — the service runs
# and users are added later (each add regenerates the config).
if [[ ! -f /etc/sing-box/config.json ]]; then
    cat > /etc/sing-box/config.json <<'EOF'
{
  "inbounds": [
    {
      "type": "anytls",
      "tag": "anytls-in",
      "listen": "127.0.0.1",
      "listen_port": 14443,
      "users": [],
      "tls": {
        "enabled": true,
        "certificate_path": "/etc/xray/cert.crt",
        "key_path": "/etc/xray/private.key"
      }
    }
  ]
}
EOF
    chmod 600 /etc/sing-box/config.json
    # v2.48: the fallback used to write an AnyTLS-only config, wiping
    # the TUIC inbound on an AnyTLS re-install. If TUIC is installed,
    # re-add its inbound via the shared builder.
    if [[ -f /etc/vpn/tuic-installed || -s /etc/sing-box/tuic-users.db ]] && [[ -f "$SCRIPT_DIR/anytls/rebuild-config.sh" ]]; then
        bash "$SCRIPT_DIR/anytls/rebuild-config.sh" 2>/dev/null || true
    fi
fi

cat > /etc/systemd/system/sing-box.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=sing-box (AnyTLS server)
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

# Regenerate the HAProxy config so the new SNI rule takes effect.
bash /etc/autoscriptvpn/tools/haproxy.sh regen 2>/dev/null \
    || bash "$SCRIPT_DIR/tools/haproxy.sh" regen 2>/dev/null || true
# HAProxy is installed later (module ~20) — on a fresh install it
# is not up yet, so an unconditional restart is a silent no-op.
# Only restart it when it is actually running (e.g. an AnyTLS
# re-install on a live server).
if systemctl is-active --quiet haproxy 2>/dev/null; then
    systemctl restart haproxy 2>/dev/null || true
    # v2.52: the old `|| true` never verified the restart — a failed
    # restart left the front door down while the module reported
    # success. Check it is active and fail loudly if it is not.
    systemctl is-active --quiet haproxy 2>/dev/null \
        || { err "HAProxy failed to restart after the AnyTLS regen — ports 80/443 may be down. Check 'systemctl status haproxy'."; _sb_restore; exit 1; }
fi

# AnyTLS needs the Let's Encrypt cert covering the AnyTLS subdomain
# (sing-box certificate_path / key_path point at /etc/xray/cert.crt +
# /etc/xray/private.key). A cert-expansion failure must be FATAL
# (v2.47): falling back to the main-domain cert is an SNI mismatch
# for the AnyTLS subdomain. Verify cert + config + the 127.0.0.1:14443
# listener, as in tuic.sh.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — AnyTLS (sing-box) cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    _sb_restore; exit 1
fi
if ! openssl x509 -in /etc/xray/cert.crt -noout -text 2>/dev/null | grep -q "DNS:$ANYTLS_DOMAIN"; then
    # v2.54: degrade instead of failing — the service still runs with the main-domain cert.
    warn "Certificate does not cover $ANYTLS_DOMAIN — AnyTLS serves the main-domain cert (SNI mismatch). Fix DNS/ACME for $ANYTLS_DOMAIN, then re-run install/anytls.sh."
fi
if ! /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
    err "sing-box config check failed for /etc/sing-box/config.json."
    _sb_restore; exit 1
fi
enable_service sing-box || { err "sing-box (AnyTLS) failed to start."; _sb_restore; exit 1; }
# v2.55 (E7): patient listener wait. sing-box needs longer than the
# old 3x2s loop to bind on a busy first install — all 3 attempts
# failed while the service was healthy and listening seconds
# later. Poll without restarting: restarting a starting service
# kills its listener window and makes the check fail forever.
if ! verify_listener tcp 127.0.0.1 14443 30; then
    # One restart, then a short second wait, in case the first start
    # died (e.g. a transient cert-read race).
    systemctl restart sing-box >/dev/null 2>&1 || true
    if ! verify_listener tcp 127.0.0.1 14443 10; then
        err "sing-box (AnyTLS) is not listening on 127.0.0.1:14443 after 30s (+10s after one restart) — check 'systemctl status sing-box' and 'sing-box check -c /etc/sing-box/config.json'."
        _sb_restore; exit 1
    fi
fi
ok "AnyTLS installed ($SB_VER_ACTUAL). SNI: $ANYTLS_DOMAIN | Port: 443 (via HAProxy) | Config: /etc/sing-box/config.json | Users: /etc/sing-box/users.db"
