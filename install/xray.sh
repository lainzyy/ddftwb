#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/xray.sh
#  Installs Xray-core + Nginx site + Let's Encrypt certificate.
#
#  Download: exactly the old AutoscriptXRAY method —
#  https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip
#  (amd64). On ARM the same XTLS source is used with the matching
#  release: Xray-linux-arm64-v8a.zip (arm64) or
#  Xray-linux-arm32-v7a.zip (armv7) — the amd64 zip cannot run on ARM.
#
#  Fixes vs the old script (learned from a real install):
#   - acme.sh default CA is set to Let's Encrypt (ZeroSSL asks for
#     an email and fails unattended), and the certificate is issued
#     with --webroot through Nginx instead of --standalone, so the
#     HTTP-01 challenge is served correctly.
#   - the Xray config enables the statistics API (stats + policy +
#     dokodemo-door "api" inbound on 127.0.0.1:10085) so per-user
#     traffic can be measured for the usage monitor.
#   - config files are installed 644 (Xray runs as root, Nginx
#     workers need to read the site config).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "xray" \
    /usr/local/bin/xray \
    /etc/xray/config.json \
    /etc/xray/domain \
    /etc/systemd/system/xray.service \
    /etc/vpn/mkcp.conf \
    /etc/vpn/reality.conf || exit 1

BASE_DIR="$SCRIPT_DIR"

command -v nginx >/dev/null 2>&1 || {
    err "Nginx is not installed. Run install/nginx.sh first."
    exit 1
}
[[ -f "$BASE_DIR/config/xray.json" ]] || {
    err "xray.json not found in $BASE_DIR/config."
    exit 1
}
[[ -f "$BASE_DIR/config/xray.conf" ]] || {
    err "xray.conf not found in $BASE_DIR/config."
    exit 1
}

run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing Xray dependencies" apt install -y curl wget socat cron jq unzip gnupg coreutils lsof qrencode \
    ca-certificates || warn "Some Xray dependencies failed to install."

mkdir -p /etc/xray /var/log/xray /usr/local/bin || exit 1

# ---------- download Xray (old repo's exact URL) ----------
# The binary is architecture-specific: the old script hard-coded the
# amd64 zip, which cannot run on ARM (Exec format error). detect_arch
# picks the matching official XTLS release for this CPU — amd64 keeps
# the exact old URL; arm64/armv7 use the same XTLS source.
# Pinned Xray version (v2.52): the download URL is versioned so the
# SHA-256 in install/checksums.sha256 is stable — the old "latest"
# URL could not be pinned. Bump XRAY_VER + the hashes together.
XRAY_VER="26.11.9"
step "Downloading Xray Core..."
ARCH="$(detect_arch)"
case "$ARCH" in
    arm64) XRAY_ZIP="Xray-linux-arm64-v8a.zip" ;;
    armv7) XRAY_ZIP="Xray-linux-arm32-v7a.zip" ;;
    *) XRAY_ZIP="Xray-linux-64.zip" ;;
esac
XRAY_DOWNLOAD=$(mktemp -d) || exit 1
_INSTALL_CLEANUP_PATHS+=("$XRAY_DOWNLOAD")
if ! download "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VER}/${XRAY_ZIP}" "$XRAY_DOWNLOAD/xray.zip"; then
    err "Failed to download Xray Core."
    exit 1
fi
# Versioned URL (v2.52): verify_sha256 fails loudly on a mismatch.
verify_sha256 "$XRAY_DOWNLOAD/xray.zip" "xray-$ARCH" || exit 1
unzip -o "$XRAY_DOWNLOAD/xray.zip" -d "$XRAY_DOWNLOAD" >/dev/null 2>&1 || {
    err "Failed to extract the Xray archive."
    exit 1
}
[[ -x "$XRAY_DOWNLOAD/xray" ]] || {
    err "Xray binary missing from the downloaded archive."
    exit 1
}
install_binary "$XRAY_DOWNLOAD/xray" /usr/local/bin/xray || {
    err "Failed to install the Xray binary."
    exit 1
}
rm -rf -- "$XRAY_DOWNLOAD"

# ---------- domain ----------
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$domain" ]] || {
    err "File /root/domain not found. Run setup.sh first."
    exit 1
}
printf '%s\n' "$domain" >/etc/xray/domain || exit 1

# ---------- certificate (v2.54: never aborts the module) ----------
# Let's Encrypt via webroot with retries -> ZeroSSL -> self-signed fallback
# (see obtain_certificate in install/common.sh). The old code exited here
# on one ACME failure, which also killed stunnel / Hysteria2 / sing-box /
# Juicity / IKEv2 because /etc/xray/cert.crt never existed. Now the install
# always continues; a self-signed stand-in is replaced on the next run (or
# by tools/cert-renew.sh) once DNS / the firewall are fixed.
systemctl enable cron >/dev/null 2>&1 || true
systemctl restart cron >/dev/null 2>&1 || true
mkdir -p /var/www/html || exit 1
systemctl start nginx 2>/dev/null || true
_NEED_CERT=0
if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
    _NEED_CERT=1
elif [[ -f /etc/vpn/cert-selfsigned ]]; then
    _NEED_CERT=1
elif ! certificate_usable "$domain" /etc/xray/cert.crt /etc/xray/private.key; then
    _NEED_CERT=1
elif ! openssl x509 -in /etc/xray/cert.crt -noout -checkhost "$domain" >/dev/null 2>&1; then
    _NEED_CERT=1
fi
if ((_NEED_CERT == 1)); then
    obtain_certificate "$domain" || true
fi
certificate_usable "$domain" /etc/xray/cert.crt /etc/xray/private.key ||
    {
        err "No valid matching certificate/key for $domain — aborting the Xray module."
        exit 1
    }
chmod 600 /etc/xray/private.key 2>/dev/null || true
chmod 644 /etc/xray/cert.crt 2>/dev/null || true

# ---------- Xray config + Nginx site (domain substituted, 644) ----------
# mKCP seed: a shared mask password for the VMess/VLESS mKCP inbounds
# (finalmask mkcp-legacy). Generated once, stored in /etc/vpn/mkcp.conf
# (600), reused on every reinstall so existing client links keep working.
mkdir -p /etc/vpn || exit 1
if [[ -f /etc/vpn/mkcp.conf ]] && grep -q "^MKCP_SEED=" /etc/vpn/mkcp.conf; then
    MKCP_SEED=$(grep "^MKCP_SEED=" /etc/vpn/mkcp.conf | cut -d= -f2- | tr -d '[:space:]')
fi
if [[ -z "${MKCP_SEED:-}" ]]; then
    MKCP_SEED=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)
    printf 'MKCP_SEED=%s\n' "$MKCP_SEED" >/etc/vpn/mkcp.conf
    chmod 600 /etc/vpn/mkcp.conf || exit 1
fi
# REALITY keypair: X25519 keys for the VLESS Reality inbound (TCP 8443).
# Generated once, stored in /etc/vpn/reality.conf (600), reused on every
# reinstall so existing Reality links keep working. The private key is
# NEVER printed in full and NEVER committed to the repo — only the
# public key is shown to clients (menu / account display).
# dest/sni default to www.google.com (the site whose TLS handshake the
# server mimics). They can be changed to a Facebook domain in
# /etc/vpn/reality.conf if the traffic should count against a
# Facebook-only bundle — the dest must answer a real TLS handshake
# (verified live: both www.google.com and www.facebook.com answer).
REALITY_DEST="www.google.com:443"
REALITY_SNI="www.google.com"
if [[ -s /etc/vpn/reality.conf ]]; then
    _rv=$(grep "^REALITY_PRIVATE_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_PRIVKEY="$_rv"
    _rv=$(grep "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_PUBKEY="$_rv"
    _rv=$(grep "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_SHORTID="$_rv"
    _rv=$(grep "^REALITY_DEST=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_DEST="$_rv"
    _rv=$(grep "^REALITY_SNI=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_SNI="$_rv"
fi
if [[ -z "${REALITY_PRIVKEY:-}" ]]; then
    if command -v xray >/dev/null 2>&1; then
        _rk=$(xray x25519 2>/dev/null || true)
        REALITY_PRIVKEY=$(printf '%s' "$_rk" | awk -F': ' '/^PrivateKey/{print $2}' | tr -d '[:space:]')
        REALITY_PUBKEY=$(printf '%s' "$_rk" | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    fi
    if [[ -z "${REALITY_PRIVKEY:-}" ]]; then
        # Fallback: a 32-byte random key, base64url-encoded (no padding).
        REALITY_PRIVKEY=$(head -c 32 /dev/urandom | base64 -w0 | tr '+/' '-_' | tr -d '=')
        REALITY_PUBKEY=$(xray x25519 -i "$REALITY_PRIVKEY" 2>/dev/null | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    fi
    REALITY_SHORTID=$(tr -dc 'a-f0-9' </dev/urandom | head -c 8)
    # Guard the public key BEFORE writing the file — a Reality inbound
    # with an empty public key breaks every client. (v2.52: this guard
    # used to sit inside the heredoc below, where it was written into
    # the config file as a literal line and never executed.)
    [[ -n "${REALITY_PUBKEY:-}" ]] || {
        err "Could not derive the VLESS Reality public key — aborting (a Reality inbound with an empty public key would break every client)."
        exit 1
    }
    cat >/etc/vpn/reality.conf <<EOF || exit 1
# 2026//ddftwb
REALITY_PRIVATE_KEY="$REALITY_PRIVKEY"
REALITY_PUBLIC_KEY="$REALITY_PUBKEY"
REALITY_SHORT_ID="$REALITY_SHORTID"
REALITY_DEST="$REALITY_DEST"
REALITY_SNI="$REALITY_SNI"
REALITY_PORT="8443"
EOF
    chmod 600 /etc/vpn/reality.conf || exit 1
fi
# Repair a partial reality.conf (key present but public key / short ID
# missing): derive the public key from the private key, generate a
# short ID, and save both back so the config never has empty values.
if [[ -n "${REALITY_PRIVKEY:-}" ]]; then
    if [[ -z "${REALITY_PUBKEY:-}" ]] && command -v xray >/dev/null 2>&1; then
        REALITY_PUBKEY=$(xray x25519 -i "$REALITY_PRIVKEY" 2>/dev/null | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    fi
    if [[ -z "${REALITY_SHORTID:-}" ]]; then
        REALITY_SHORTID=$(tr -dc 'a-f0-9' </dev/urandom | head -c 8)
    fi
    # Rewrite the file when a line is missing OR its value is empty
    # (v2.52: the old check only looked for the line, so a file with
    # REALITY_PUBLIC_KEY="" — exactly what the heredoc bug wrote —
    # was never repaired and grep-based readers showed broken links).
    _pub_val=$(grep "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    _sid_val=$(grep "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    if ! grep -q "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null ||
        ! grep -q "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null ||
        [[ -z "$_pub_val" ]] || [[ -z "$_sid_val" ]]; then
        {
            printf '# 2026//ddftwb\n'
            printf 'REALITY_PRIVATE_KEY="%s"\n' "$REALITY_PRIVKEY"
            printf 'REALITY_PUBLIC_KEY="%s"\n' "${REALITY_PUBKEY:-}"
            printf 'REALITY_SHORT_ID="%s"\n' "$REALITY_SHORTID"
            printf 'REALITY_DEST="%s"\n' "$REALITY_DEST"
            printf 'REALITY_SNI="%s"\n' "$REALITY_SNI"
            printf 'REALITY_PORT="8443"\n'
        } >/etc/vpn/reality.conf
        chmod 600 /etc/vpn/reality.conf || exit 1
    fi
fi
# Back up the live config before the template overwrites it (v2.47),
# and refuse to continue if the live config is unparsable — the
# client-merge below would otherwise silently drop every user.
if [[ -f /etc/xray/config.json ]]; then
    if ! cp -f /etc/xray/config.json /etc/xray/config.json.bak ||
        ! chmod 600 /etc/xray/config.json.bak; then
        err "Could not back up the existing Xray config."
        exit 1
    fi
    if command -v jq >/dev/null 2>&1 && ! jq empty /etc/xray/config.json 2>/dev/null; then
        err "Existing /etc/xray/config.json is unparsable — refusing to overwrite it (backup at /etc/xray/config.json.bak). Fix or remove it and re-run."
        exit 1
    fi
fi
# Render and merge privately; the live config is replaced only after validation.
command -v jq >/dev/null 2>&1 || {
    err "jq is required to preserve Xray users."
    exit 1
}
XRAY_STAGE=$(mktemp -d /etc/xray/.install.XXXXXX) || exit 1
_INSTALL_CLEANUP_PATHS+=("$XRAY_STAGE")
NEW_XRAY_CFG="$XRAY_STAGE/config.json"
sed -e "s/__DOMAIN__/$domain/g" -e "s/__MKCP_SEED__/$MKCP_SEED/g" \
    -e "s|__REALITY_PRIVATE_KEY__|${REALITY_PRIVKEY:-}|g" \
    -e "s|__REALITY_SHORT_ID__|${REALITY_SHORTID:-}|g" \
    -e "s|__REALITY_DEST__|${REALITY_DEST:-www.google.com:443}|g" \
    -e "s|__REALITY_SNI__|${REALITY_SNI:-www.google.com}|g" \
    "$BASE_DIR/config/xray.json" >"$NEW_XRAY_CFG" || {
    err "Could not render the Xray template."
    exit 1
}
NEW_NGINX_SITE="$XRAY_STAGE/xray.conf"
sed "s/__DOMAIN__/$domain/g" "$BASE_DIR/config/xray.conf" >"$NEW_NGINX_SITE" || exit 1
chmod 600 "$NEW_XRAY_CFG" || exit 1
chmod 644 "$NEW_NGINX_SITE" || exit 1
# The template contains the TLS-only panel location. Keep the candidate
# private until both Xray and the shared gateway transaction validate it.
nginx_site_compat "$NEW_NGINX_SITE" || exit 1
# Regenerating config.json from the template wipes every V2Ray user
# (the template has empty client lists) — carry the saved clients
# into the new config. Found live 2026-12-03: the v2.30 update
# re-ran this installer and all 11 VLESS users vanished from Xray
# (their /etc/vpn/users/ records survived, so V2Ray "stopped
# working" for everyone until they were restored by hand). New
# inbounds that did not exist before (vmess-mkcp, vless-mkcp,
# vless-xhttp-h3) are populated from the matching WS inbound's clients.
if [[ -f /etc/xray/config.json ]]; then
    if ! xray_merge_clients "$NEW_XRAY_CFG" /etc/xray/config.json "$XRAY_STAGE/merged.json"; then
        err "Could not preserve existing Xray users — keeping the live config."
        exit 1
    fi
    mv -f "$XRAY_STAGE/merged.json" "$NEW_XRAY_CFG" || exit 1
fi

# ---------- Xray service ----------
cat >/etc/systemd/system/xray.service <<'EOF' || exit 1
# 2026//ddftwb
[Unit]
Description=Xray Service
Documentation=https://xtls.github.io/
After=network.target nss-lookup.target
# The default rate limit (5 starts in 10s) takes Xray down when several
# user operations restart it in a row — found live 2026-12-03, when a
# restore of 11 users tripped "start-limit-hit" and Xray stayed failed
# until `systemctl reset-failed`. 30 starts in 60s still stops a real
# restart loop while allowing bulk user work.
StartLimitIntervalSec=60
StartLimitBurst=30

[Service]
User=root
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray -config /etc/xray/config.json
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/xray.service || exit 1

nginx -t >/dev/null 2>&1 || {
    err "Invalid Nginx configuration."
    nginx -t || true
    exit 1
}
[[ -x /usr/local/bin/xray ]] || {
    err "Xray binary missing."
    exit 1
}
xray -test -config "$NEW_XRAY_CFG" >"$XRAY_STAGE/test.log" 2>&1 ||
    {
        err "Invalid Xray configuration — keeping the live config:"
        tail -n 15 "$XRAY_STAGE/test.log" >&2
        exit 1
    }
chmod 600 "$NEW_XRAY_CFG" && mv -f "$NEW_XRAY_CFG" /etc/xray/config.json || exit 1

systemctl daemon-reload || exit 1
if ! enable_service xray; then
    if [[ -f /etc/xray/config.json.bak ]]; then
        if ! cp -f /etc/xray/config.json.bak /etc/xray/config.json ||
            ! chmod 600 /etc/xray/config.json ||
            ! systemctl restart xray 2>/dev/null; then
            err "Could not restore the previous Xray service; check /etc/xray/config.json.bak."
        fi
    fi
    exit 1
fi
python3 "$SCRIPT_DIR/tools/gateway.py" install-site "$NEW_NGINX_SITE" ||
    {
        err "Could not apply the Nginx/gateway site; the previous site was restored."
        exit 1
    }

cat >>/root/log-install.txt <<EOF

----------------------------------------
XRAY PANEL
----------------------------------------
Xray VMess TLS      : 443
Xray VMess None TLS : 80
Xray VMess gRPC     : 443
Xray VLESS TLS      : 443
Xray VLESS None TLS : 80
Xray VLESS gRPC     : 443
Xray Trojan TLS     : 443
Xray Trojan gRPC    : 443
Xray VLESS Reality : 8443 (TCP, plain REALITY)
Xray Shadowsocks WS TLS     : 443
Xray Shadowsocks WS None TLS: 80
Xray Shadowsocks gRPC       : 443
----------------------------------------
EOF

ok "Xray installed. Config: /etc/xray/config.json | Nginx site: /etc/nginx/conf.d/xray.conf"
