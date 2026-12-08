#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/anytls.sh
#  Installs AnyTLS (TLS-based proxy) on TCP port 443, behind
#  HAProxy, on a dedicated subdomain SNI.
#
#  A dedicated SNI selects TLS passthrough before the shared HTTPS/SSH
#  dispatcher. The client must use that name and a matching certificate.
#  sing-box serves AnyTLS and TUIC; Xray remains the other proxy core.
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

[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}
installer_lock || exit 1

DOMAIN=$(normalize_domain "$(cat /etc/xray/domain 2>/dev/null || cat /root/domain 2>/dev/null || echo "")")
valid_domain "$DOMAIN" || {
    err "Valid main domain not found (/etc/xray/domain). Install Xray first."
    exit 1
}
echo ""
echo "AnyTLS needs its own subdomain (a DNS A record pointing at"
echo "this server), so HAProxy can route it on port 443."
ANYTLS_DOMAIN=""
# v2.54: on a retry / re-run reuse the saved subdomain instead of asking again.
if [[ -s /etc/vpn/anytls.conf ]]; then
    ANYTLS_DOMAIN="$(grep -oP '^ANYTLS_DOMAIN=\K.+' /etc/vpn/anytls.conf 2>/dev/null | tr -d '[:space:]')"
fi
if [[ -z "$ANYTLS_DOMAIN" && -s "${AUTOVPN_PROMPT_STATE_FILE:-}" ]]; then
    ANYTLS_DOMAIN=$(cat "$AUTOVPN_PROMPT_STATE_FILE")
fi
if [[ -z "$ANYTLS_DOMAIN" && "${AUTOVPN_RETRY:-0}" != "1" ]]; then
    while true; do
        ANYTLS_DOMAIN=""
        read -rp "AnyTLS domain [anytls.$DOMAIN]: " ANYTLS_DOMAIN || {
            ANYTLS_DOMAIN="anytls.$DOMAIN"
            break
        }
        ANYTLS_DOMAIN=$(normalize_domain "${ANYTLS_DOMAIN:-anytls.$DOMAIN}")
        if valid_domain "$ANYTLS_DOMAIN" && [[ "$ANYTLS_DOMAIN" != "$DOMAIN" ]]; then break; fi
        err "AnyTLS requires a valid domain distinct from the main domain."
    done
fi
ANYTLS_DOMAIN="$(normalize_domain "${ANYTLS_DOMAIN:-}")"
[[ -z "$ANYTLS_DOMAIN" ]] && ANYTLS_DOMAIN="anytls.$DOMAIN"

if [[ "$ANYTLS_DOMAIN" == "$DOMAIN" ]] || ! valid_domain "$ANYTLS_DOMAIN"; then
    err "AnyTLS requires a valid domain distinct from the main domain."
    exit 1
fi
if [[ -n "${AUTOVPN_PROMPT_STATE_FILE:-}" ]]; then
    printf '%s\n' "$ANYTLS_DOMAIN" >"$AUTOVPN_PROMPT_STATE_FILE" || exit 1
fi

step "Installing AnyTLS (sing-box) on $ANYTLS_DOMAIN..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

# AnyTLS routing and certificate verification must use the same SNI.
if [[ -f /etc/vpn/cert-selfsigned ]] ||
    ! openssl x509 -in /etc/xray/cert.crt -noout -checkend 86400 >/dev/null 2>&1 ||
    ! openssl x509 -in /etc/xray/cert.crt -noout -checkhost "$ANYTLS_DOMAIN" >/dev/null 2>&1; then
    domain_dns_check "$ANYTLS_DOMAIN" || {
        err "AnyTLS DNS is not ready; a matching certificate is required."
        exit 1
    }
    bash "$SCRIPT_DIR/tools/cert-renew.sh" "$DOMAIN" --no-menu --extra-domain "$ANYTLS_DOMAIN" ||
        {
            err "Could not obtain a matching AnyTLS certificate; keep the dedicated SNI and fix DNS/ACME."
            exit 1
        }
fi
openssl x509 -in /etc/xray/cert.crt -noout -checkhost "$ANYTLS_DOMAIN" >/dev/null 2>&1 ||
    {
        err "Certificate does not match the AnyTLS SNI."
        exit 1
    }

singbox_install_begin || exit 1

# --- Download pinned sing-box (amd64/arm64/armv7) ---
step "Downloading sing-box..."
ARCH="$(detect_arch)"
case "$ARCH" in
    amd64) SB_ARCH="amd64" ;;
    arm64) SB_ARCH="arm64" ;;
    *) SB_ARCH="armv7" ;;
esac
# Pinned sing-box version (v2.52): versioned URL so the SHA-256 in
# install/checksums.sha256 is stable — the old API "latest" lookup
# could not be pinned. Bump SB_VER + the hashes together.
SB_VER="1.14.7"
SB_TGZ="/tmp/sing-box-$SB_VER-linux-$SB_ARCH.tar.gz"
download "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-linux-$SB_ARCH.tar.gz" "$SB_TGZ" ||
    {
        err "Failed to download sing-box $SB_VER."
        exit 1
    }
# Versioned URL (v2.52): verify_sha256 fails loudly on a mismatch.
verify_sha256 "$SB_TGZ" "sing-box-$SB_ARCH" || { exit 1; }
tar -xzf "$SB_TGZ" -C /tmp 2>/dev/null || {
    err "Failed to extract sing-box."
    exit 1
}
if ! install -m 755 "/tmp/sing-box-$SB_VER-linux-$SB_ARCH/sing-box" /usr/local/bin/.sing-box.new ||
    ! mv -f /usr/local/bin/.sing-box.new /usr/local/bin/sing-box; then
    err "Failed to install the sing-box binary."
    exit 1
fi
rm -rf "$SB_TGZ" "/tmp/sing-box-$SB_VER-linux-$SB_ARCH"
SB_VER_ACTUAL=$(/usr/local/bin/sing-box version 2>/dev/null | head -n1 || echo "unknown")

mkdir -p /etc/sing-box || exit 1
touch /etc/sing-box/users.db || exit 1
chmod 600 /etc/sing-box/users.db || exit 1 # v2.48: user DB holds passwords — root-only
# Remember the subdomain so HAProxy regen() can route it.
mkdir -p /etc/vpn
printf 'ANYTLS_DOMAIN=%s\n' "$ANYTLS_DOMAIN" >/etc/vpn/anytls.conf && chmod 600 /etc/vpn/anytls.conf || exit 1

# The shared account helper validates a private candidate under the same
# lock as CLI/bot operations. The installer starts the service below.
if [[ ! -f "$SCRIPT_DIR/anytls/rebuild-config.sh" ]] || ! bash "$SCRIPT_DIR/anytls/rebuild-config.sh" --no-restart; then
    err "Could not rebuild the sing-box configuration. Existing accounts were retained."
    exit 1
fi

cat >/etc/systemd/system/sing-box.service <<'EOF' || {
# 2026//ddftwb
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
    err "Could not write the sing-box service unit."
    exit 1
}
chmod 644 /etc/systemd/system/sing-box.service || exit 1

# AnyTLS needs the Let's Encrypt cert covering the AnyTLS subdomain
# (sing-box certificate_path / key_path point at /etc/xray/cert.crt +
# /etc/xray/private.key). A cert-expansion failure must be FATAL
# (v2.47): falling back to the main-domain cert is an SNI mismatch
# for the AnyTLS subdomain. Verify cert + config + the 127.0.0.1:14443
# listener, as in tuic.sh.
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    warn "Let's Encrypt cert (/etc/xray/cert.crt) is missing — AnyTLS (sing-box) cannot start without it. Fix the cert (tools/cert-renew.sh), then re-run this installer."
    exit 1
fi
if ! /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
    err "sing-box config check failed for /etc/sing-box/config.json."
    exit 1
fi
enable_service sing-box || {
    err "sing-box (AnyTLS) failed to start."
    exit 1
}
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
        exit 1
    fi
fi
# On a fresh install HAProxy is installed later. Do not write an
# unvalidated config; its module will generate the route after installation.
if command -v haproxy >/dev/null 2>&1; then
    bash "$SCRIPT_DIR/tools/haproxy.sh" regen ||
        {
            err "AnyTLS gate update failed; the previous gate configuration was restored."
            exit 1
        }
else
    echo "HAProxy is not installed yet; AnyTLS routing will be validated by its module."
fi
ok "AnyTLS installed ($SB_VER_ACTUAL). SNI: $ANYTLS_DOMAIN | Port: 443 (via HAProxy) | Config: /etc/sing-box/config.json | Users: /etc/sing-box/users.db"
