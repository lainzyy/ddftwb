#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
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

BASE_DIR="$REPO_DIR"
[[ -d "$BASE_DIR" ]] || BASE_DIR="$SCRIPT_DIR"

command -v nginx >/dev/null 2>&1 || { err "Nginx is not installed. Run install/nginx.sh first."; exit 1; }
[[ -f "$BASE_DIR/config/xray.json" ]] || { err "xray.json not found in $BASE_DIR/config."; exit 1; }
[[ -f "$BASE_DIR/config/xray.conf" ]] || { err "xray.conf not found in $BASE_DIR/config."; exit 1; }

run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing Xray dependencies" apt install -y curl wget socat cron jq unzip gnupg coreutils lsof qrencode \
    ca-certificates || warn "Some Xray dependencies failed to install."

mkdir -p /etc/xray /var/log/xray /usr/local/bin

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
    *)     XRAY_ZIP="Xray-linux-64.zip" ;;
esac
mkdir -p /tmp/xray
if ! download "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VER}/${XRAY_ZIP}" /tmp/xray.zip; then
    err "Failed to download Xray Core."
    exit 1
fi
# Versioned URL (v2.52): verify_sha256 fails loudly on a mismatch.
verify_sha256 /tmp/xray.zip "xray-$ARCH" || exit 1
unzip -o /tmp/xray.zip -d /tmp/xray >/dev/null 2>&1 || { err "Failed to extract the Xray archive."; exit 1; }
[[ -x /tmp/xray/xray ]] || { err "Xray binary missing from the downloaded archive."; exit 1; }
install -m 755 /tmp/xray/xray /usr/local/bin/xray || { err "Failed to install the Xray binary."; exit 1; }
rm -rf /tmp/xray /tmp/xray.zip

# ---------- domain ----------
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$domain" ]] || { err "File /root/domain not found. Run setup.sh first."; exit 1; }
printf '%s\n' "$domain" > /etc/xray/domain

# _write_nginx_site — regenerate /etc/nginx/conf.d/xray.conf from the
# template with the current front-door binds. The nginx listen
# addresses are template placeholders (__NGINX_HTTP_BIND__ etc.) in
# config/xray.conf, substituted HERE — the single place that decides
# public vs loopback for the generated site file. (v3 AVP-122: the
# cert issue below needs nginx serving the HTTP-01 challenge, so the
# fixed template must be in place BEFORE the cert operation — the old
# order needed the possibly-broken on-disk config to work first, and
# a stale template aborted the whole module even though the fix was
# already in the repo.) HAProxy enabled => nginx on loopback
# 127.0.0.1:10080/10443; HAProxy disabled => nginx on public 80/443.
# (tools/haproxy.sh enable/disable still moves the LIVE file between
# the same two states — it operates on the already-substituted literal
# lines, so it keeps working unchanged.) Returns 1 on template drift
# or a write failure.
_write_nginx_site() {
    local _http _http6 _https _https6
    if systemctl is-enabled haproxy 2>/dev/null | grep -q '^enabled'; then
        _http="127.0.0.1:10080"
        _http6="[::1]:10080"
        _https="127.0.0.1:10443 ssl http2"
        _https6="[::1]:10443 ssl http2"
    else
        _http="80"
        _http6="[::]:80"
        _https="443 ssl http2"
        _https6="[::]:443 ssl http2"
    fi
    sed -e "s/__DOMAIN__/$domain/g" \
        -e "s|__NGINX_HTTP_BIND_V6__|$_http6|g" \
        -e "s|__NGINX_HTTP_BIND__|$_http|g" \
        -e "s|__NGINX_HTTPS_BIND_V6__|$_https6|g" \
        -e "s|__NGINX_HTTPS_BIND__|$_https|g" \
        "$BASE_DIR/config/xray.conf" > /etc/nginx/conf.d/xray.conf || return 1
    # Guard: a leftover placeholder means the template drifted (a bind
    # line was renamed or a new one added) — fail loudly instead of
    # writing a config nginx cannot parse.
    if grep -q '__NGINX_[A-Z_]*__' /etc/nginx/conf.d/xray.conf; then
        err "Nginx site still contains an unsubstituted __NGINX_*__ placeholder — the template drifted. Fix config/xray.conf and re-run."
        return 1
    fi
    chmod 644 /etc/nginx/conf.d/xray.conf
    # Regenerating xray.conf from the template wipes the /panel/
    # location the Web UI installer added — put it back when the Web
    # UI exists.
    ensure_panel_location
    return 0
}

# ---------- acme.sh (Let's Encrypt by default) ----------
systemctl enable cron >/dev/null 2>&1 || true
systemctl restart cron >/dev/null 2>&1 || true

if [[ ! -f ~/.acme.sh/acme.sh ]]; then
    step "Installing acme.sh (pinned v3.1.1)..."
    # v2.47: NO `curl | sh`. Download the pinned source archive,
    # verify it is non-empty and contains the acme.sh marker, then
    # run its own installer from disk. A failed download or marker
    # check aborts instead of executing unknown bytes.
    ACME_VER="3.1.1"
    ACME_TGZ="/tmp/acme.sh-${ACME_VER}.tar.gz"
    if download "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${ACME_VER}.tar.gz" "$ACME_TGZ" \
        && [[ -s "$ACME_TGZ" ]] \
        && tar -tzf "$ACME_TGZ" 2>/dev/null | grep -q "acme.sh-${ACME_VER}/acme.sh"; then
        rm -rf "/tmp/acme.sh-${ACME_VER}"
        tar -xzf "$ACME_TGZ" -C /tmp 2>/dev/null || { err "Failed to extract the acme.sh archive."; exit 1; }
        if grep -q 'PROJECT_NAME="acme.sh"' "/tmp/acme.sh-${ACME_VER}/acme.sh" 2>/dev/null; then
            (cd "/tmp/acme.sh-${ACME_VER}" && sh acme.sh --install >/dev/null 2>&1) \
                || warn "acme.sh install reported an error."
            # Marker so uninstall.sh only removes an acme.sh this
            # project installed (v2.47).
            [[ -f ~/.acme.sh/acme.sh ]] && touch /etc/vpn/acme-project-installed 2>/dev/null || true
        else
            err "Downloaded acme.sh archive failed the marker check — refusing to run it."
            rm -rf "$ACME_TGZ" "/tmp/acme.sh-${ACME_VER}"
            exit 1
        fi
        rm -rf "$ACME_TGZ" "/tmp/acme.sh-${ACME_VER}"
    else
        err "Failed to download the pinned acme.sh ${ACME_VER} archive."
        exit 1
    fi
fi
chmod +x ~/.acme.sh/acme.sh 2>/dev/null || true
~/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
~/.acme.sh/acme.sh --register-account -m "admin@$domain" >/dev/null 2>&1 || true

# ---------- issue certificate via webroot (Nginx serves the challenge) ----------
step "Issuing SSL certificate for $domain (Let's Encrypt, webroot)..."
mkdir -p /var/www/html
# Re-issue when the cert is missing, expired, or does not cover the
# domain (v2.47): the old `[[ ! -f cert.crt ]]` skip kept a stale /
# wrong-domain cert forever and Xray served it. Computed BEFORE the
# nginx site is written (v3.0.1): the placeholder below needs it.
_NEED_CERT=0
if [[ ! -f /etc/xray/cert.crt || ! -f /etc/xray/private.key ]]; then
    _NEED_CERT=1
elif ! openssl x509 -in /etc/xray/cert.crt -noout -checkend 0 2>/dev/null; then
    _NEED_CERT=1
elif ! openssl x509 -in /etc/xray/cert.crt -noout -text 2>/dev/null | grep -q "DNS:$domain"; then
    _NEED_CERT=1
fi
# v3.0.1: placeholder self-signed cert (fresh-install chicken-and-egg).
# The nginx TLS site references /etc/xray/cert.crt + private.key, so
# `nginx -t` fails when the files do not exist yet — on a fresh
# install that aborted the whole Xray module BEFORE the LE issue
# could run, cascading into 14 failed modules (found live 2026-12-06,
# Hostinger v3.0 first run). A temporary self-signed cert lets nginx -t
# pass and nginx serve the HTTP-01 challenge; the real LE cert
# replaces it below. The placeholder is deliberately issued WITHOUT a
# SAN, so the check above still treats it as "not a real cert" and a
# resume always re-issues. It is generated ONLY when the files are
# missing entirely (a stale-but-present cert already lets nginx -t
# pass, and the LE issue replaces it). If the LE issue/install fails,
# the placeholder is removed again (EXIT trap) so no service can ever
# start with a self-signed cert and the failure state is exactly as
# before this fix. (Modules run via `bash script` from run_module(),
# so this trap is scoped to this process.)
_PLACEHOLDER_CERT=0
_LE_CERT_OK=0
_cleanup_placeholder() {
    if (( _PLACEHOLDER_CERT == 1 )) && (( _LE_CERT_OK == 0 )); then
        rm -f /etc/xray/cert.crt /etc/xray/private.key
    fi
}
trap _cleanup_placeholder EXIT
if (( _NEED_CERT == 1 )) && [[ ! -f /etc/xray/cert.crt || ! -f /etc/xray/private.key ]]; then
    if openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout /etc/xray/private.key -out /etc/xray/cert.crt \
        -days 1 -subj "/CN=$domain" >/dev/null 2>&1; then
        chmod 600 /etc/xray/private.key
        chmod 644 /etc/xray/cert.crt
        _PLACEHOLDER_CERT=1
    else
        err "Could not generate a temporary self-signed certificate — aborting before the nginx config test."
        exit 1
    fi
fi
# v3 AVP-122: install the fixed nginx template FIRST and verify it —
# the on-disk config may be stale/broken (older template), and nginx
# must serve the HTTP-01 challenge for the issue to succeed.
_write_nginx_site || { err "Could not write the Nginx site config — aborting before the certificate issue."; exit 1; }
nginx -t >/dev/null 2>&1 || { err "Nginx config test failed after writing the fixed template."; nginx -t || true; exit 1; }
systemctl stop nginx 2>/dev/null || true
systemctl start nginx 2>/dev/null || true
if (( _NEED_CERT == 1 )); then
    ~/.acme.sh/acme.sh --issue -d "$domain" --webroot /var/www/html \
        --keylength ec-256 --force >/dev/null 2>&1 \
        || { err "Certificate issue failed for $domain — aborting the Xray module (TLS is required). Check DNS points at this server, then re-run."; exit 1; }
fi
if [[ -f ~/.acme.sh/${domain}_ecc/fullchain.cer ]]; then
    # v2.55: --install-cert reports failure when its --reloadcmd fails,
    # even though it already copied the cert files into place. On a
    # re-run the nginx config may still be stale (a previous install
    # wrote it from an older template), so `systemctl reload nginx`
    # fails — but the cert itself is fine, and this module regenerates
    # the nginx config and restarts nginx below. Only abort when the
    # cert files are actually missing or invalid; otherwise warn and
    # continue. (Found live 2026-12-05: the v2.54 re-run aborted here
    # with a valid cert, so the broken `http2 on;` nginx config was
    # never regenerated and nginx + HAProxy stayed OFFLINE.)
    if ~/.acme.sh/acme.sh --install-cert -d "$domain" --ecc \
        --key-file /etc/xray/private.key \
        --fullchain-file /etc/xray/cert.crt \
        --reloadcmd "systemctl reload nginx" >/dev/null 2>&1; then
        :
    elif [[ -f /etc/xray/cert.crt && -f /etc/xray/private.key ]] \
        && openssl x509 -in /etc/xray/cert.crt -noout -checkend 0 2>/dev/null \
        && openssl x509 -in /etc/xray/cert.crt -noout -text 2>/dev/null | grep -q "DNS:$domain"; then
        warn "Certificate files are in place for $domain, but the nginx reload after install failed (stale nginx config — it is regenerated and nginx restarted below). Continuing."
    else
        err "Certificate install failed for $domain — aborting the Xray module."
        exit 1
    fi
    # Mirror to the standard paths other modules expect (cert_paths()
    # checks /etc/ssl/certs/vpn.crt first).
    mkdir -p /etc/ssl/private
    cp -f /etc/xray/cert.crt /etc/ssl/certs/vpn.crt 2>/dev/null || true
    cp -f /etc/xray/private.key /etc/ssl/private/vpn.key 2>/dev/null || true
    chmod 700 /etc/ssl/private 2>/dev/null || true
    chmod 600 /etc/ssl/private/vpn.key 2>/dev/null || true
    # The real LE cert is now in place (install-cert succeeded, or the
    # warn-continue path above verified real cert files for this
    # domain) — the EXIT trap must no longer remove it.
    _LE_CERT_OK=1
elif (( _NEED_CERT == 1 )); then
    # --issue reported success but there is no certificate to install:
    # never continue with the placeholder in place.
    err "Let's Encrypt issue reported success but no certificate was found for $domain — aborting the Xray module."
    exit 1
fi
chmod 600 /etc/xray/private.key 2>/dev/null || true
chmod 644 /etc/xray/cert.crt 2>/dev/null || true

# ---------- Xray config + Nginx site (domain substituted, 644) ----------
# mKCP seed: a shared mask password for the VMess/VLESS mKCP inbounds
# (finalmask mkcp-legacy). Generated once, stored in /etc/vpn/mkcp.conf
# (600), reused on every reinstall so existing client links keep working.
mkdir -p /etc/vpn
if [[ -f /etc/vpn/mkcp.conf ]] && grep -q "^MKCP_SEED=" /etc/vpn/mkcp.conf; then
    MKCP_SEED=$(grep "^MKCP_SEED=" /etc/vpn/mkcp.conf | cut -d= -f2- | tr -d '[:space:]')
fi
if [[ -z "${MKCP_SEED:-}" ]]; then
    MKCP_SEED=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
    printf 'MKCP_SEED=%s\n' "$MKCP_SEED" > /etc/vpn/mkcp.conf
    chmod 600 /etc/vpn/mkcp.conf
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
    REALITY_SHORTID=$(tr -dc 'a-f0-9' < /dev/urandom | head -c 8)
    # Guard the public key BEFORE writing the file — a Reality inbound
    # with an empty public key breaks every client. (v2.52: this guard
    # used to sit inside the heredoc below, where it was written into
    # the config file as a literal line and never executed.)
    [[ -n "${REALITY_PUBKEY:-}" ]] || { err "Could not derive the VLESS Reality public key — aborting (a Reality inbound with an empty public key would break every client)."; exit 1; }
    cat > /etc/vpn/reality.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
REALITY_PRIVATE_KEY="$REALITY_PRIVKEY"
REALITY_PUBLIC_KEY="$REALITY_PUBKEY"
REALITY_SHORT_ID="$REALITY_SHORTID"
REALITY_DEST="$REALITY_DEST"
REALITY_SNI="$REALITY_SNI"
REALITY_PORT="8443"
EOF
    chmod 600 /etc/vpn/reality.conf
fi
# Repair a partial reality.conf (key present but public key / short ID
# missing): derive the public key from the private key, generate a
# short ID, and save both back so the config never has empty values.
if [[ -n "${REALITY_PRIVKEY:-}" ]]; then
    if [[ -z "${REALITY_PUBKEY:-}" ]] && command -v xray >/dev/null 2>&1; then
        REALITY_PUBKEY=$(xray x25519 -i "$REALITY_PRIVKEY" 2>/dev/null | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    fi
    if [[ -z "${REALITY_SHORTID:-}" ]]; then
        REALITY_SHORTID=$(tr -dc 'a-f0-9' < /dev/urandom | head -c 8)
    fi
    # Rewrite the file when a line is missing OR its value is empty
    # (v2.52: the old check only looked for the line, so a file with
    # REALITY_PUBLIC_KEY="" — exactly what the heredoc bug wrote —
    # was never repaired and grep-based readers showed broken links).
    _pub_val=$(grep "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    _sid_val=$(grep "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    if ! grep -q "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null || \
       ! grep -q "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null || \
       [[ -z "$_pub_val" ]] || [[ -z "$_sid_val" ]]; then
        {
            printf '# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.\n'
            printf 'REALITY_PRIVATE_KEY="%s"\n' "$REALITY_PRIVKEY"
            printf 'REALITY_PUBLIC_KEY="%s"\n' "${REALITY_PUBKEY:-}"
            printf 'REALITY_SHORT_ID="%s"\n' "$REALITY_SHORTID"
            printf 'REALITY_DEST="%s"\n' "$REALITY_DEST"
            printf 'REALITY_SNI="%s"\n' "$REALITY_SNI"
            printf 'REALITY_PORT="8443"\n'
        } > /etc/vpn/reality.conf
        chmod 600 /etc/vpn/reality.conf
    fi
fi
# Back up the live config before the template overwrites it (v2.47),
# and refuse to continue if the live config is unparsable — the
# client-merge below would otherwise silently drop every user.
if [[ -f /etc/xray/config.json ]]; then
    cp -f /etc/xray/config.json /etc/xray/config.json.bak
    if command -v jq >/dev/null 2>&1 && ! jq empty /etc/xray/config.json 2>/dev/null; then
        err "Existing /etc/xray/config.json is unparsable — refusing to overwrite it (backup at /etc/xray/config.json.bak). Fix or remove it and re-run."
        exit 1
    fi
fi
# Save the current Xray clients BEFORE the template overwrites them —
# the merge below puts them back. Without this, a reinstall (e.g. via
# the updater) wipes every V2Ray user. Found live 2026-12-03.
OLD_XRAY_CFG=""
if command -v jq >/dev/null 2>&1 && [[ -f /etc/xray/config.json ]] \
    && jq empty /etc/xray/config.json 2>/dev/null; then
    OLD_XRAY_CFG=$(mktemp --suffix=.json)
    cp -f /etc/xray/config.json "$OLD_XRAY_CFG"
fi
sed -e "s/__DOMAIN__/$domain/g" -e "s/__MKCP_SEED__/$MKCP_SEED/g" \
    -e "s|__REALITY_PRIVATE_KEY__|${REALITY_PRIVKEY:-}|g" \
    -e "s|__REALITY_SHORT_ID__|${REALITY_SHORTID:-}|g" \
    -e "s|__REALITY_DEST__|${REALITY_DEST:-www.google.com:443}|g" \
    -e "s|__REALITY_SNI__|${REALITY_SNI:-www.google.com}|g" \
    "$BASE_DIR/config/xray.json" > /etc/xray/config.json
chmod 600 /etc/xray/config.json
# Regenerate the nginx site from the template (same function used
# before the cert issue above — one place decides public vs loopback,
# so the two writes can never drift apart).
_write_nginx_site || exit 1
# Regenerating config.json from the template wipes every V2Ray user
# (the template has empty client lists) — carry the saved clients
# into the new config. Found live 2026-12-03: the v2.30 update
# re-ran this installer and all 11 VLESS users vanished from Xray
# (their /etc/vpn/users/ records survived, so V2Ray "stopped
# working" for everyone until they were restored by hand). New
# inbounds that did not exist before (vmess-mkcp, vless-mkcp,
# vless-xhttp-h3) are populated from the matching WS inbound's clients.
if [[ -n "${OLD_XRAY_CFG:-}" && -f "$OLD_XRAY_CFG" ]]; then
    tmpcfg=$(mktemp --suffix=.json)
    if jq --slurpfile old "$OLD_XRAY_CFG" '
        ($old[0].inbounds | map({(.tag): (.settings.clients // [])}) | add) as $oldclients
        | .inbounds |= map(
            if (($oldclients[.tag] // []) | length) > 0 then
                .settings.clients = $oldclients[.tag]
            elif .tag == "vmess-mkcp" then
                .settings.clients = ($oldclients["vmess-ws-tls"] // [])
            elif (.tag == "vless-mkcp" or .tag == "vless-xhttp-h3") then
                .settings.clients = ($oldclients["vless-ws-tls"] // [])
            elif .tag == "vless-reality" then
                .settings.clients = ($oldclients["vless-ws-tls"] // [])
            else . end
        )
    ' /etc/xray/config.json > "$tmpcfg" 2>/dev/null; then
        mv -f "$tmpcfg" /etc/xray/config.json
        chmod 600 /etc/xray/config.json
    else
        rm -f "$tmpcfg"
        warn "Could not preserve existing Xray users — the new config has empty client lists."
    fi
    rm -f "$OLD_XRAY_CFG"
fi

# ---------- Xray service ----------
cat > /etc/systemd/system/xray.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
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
chmod 644 /etc/systemd/system/xray.service

nginx -t >/dev/null 2>&1 || { err "Invalid Nginx configuration."; nginx -t || true; exit 1; }
xray -test -config /etc/xray/config.json >/dev/null 2>&1 \
    || { err "Invalid Xray configuration."; exit 1; }

systemctl daemon-reload
enable_service xray || exit 1
systemctl restart nginx 2>/dev/null || warn "Nginx restart failed."

cat >> /root/log-install.txt <<EOF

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
Xray VLESS Reality : 8443 (TCP, REALITY + Vision)
Xray Shadowsocks WS TLS     : 443
Xray Shadowsocks WS None TLS: 80
Xray Shadowsocks gRPC       : 443
----------------------------------------
EOF

ok "Xray installed. Config: /etc/xray/config.json | Nginx site: /etc/nginx/conf.d/xray.conf"
