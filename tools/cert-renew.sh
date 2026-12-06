#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/cert-renew.sh — renew the Let's Encrypt
#  certificate. Usage: cert-renew.sh [domain]
#  Uses acme.sh with the Let's Encrypt CA and the webroot
#  method (Nginx serves the HTTP-01 challenge from
#  /var/www/html). The standalone method is NOT used: it
#  fails when Nginx already owns port 80.
# ==========================================================
domain=""
FORCE_RENEW=0
for _a in "$@"; do
    case "$_a" in
        --force) FORCE_RENEW=1 ;;
        *) [[ -z "$domain" ]] && domain="$_a" ;;
    esac
done
[[ -n "$domain" ]] || domain="$(cat /etc/xray/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$domain" ]] || { echo "No domain given and /etc/xray/domain is empty."; exit 1; }

if [[ ! -x ~/.acme.sh/acme.sh ]]; then
    echo "acme.sh is not installed. Run install/xray.sh first."
    exit 1
fi

~/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
mkdir -p /var/www/html

# Make sure the challenge location exists in the Nginx site.
if [[ -f /etc/nginx/conf.d/xray.conf ]] && ! grep -q "acme-challenge" /etc/nginx/conf.d/xray.conf; then
    python3 - "$domain" <<'PYEOF'
import sys
path = "/etc/nginx/conf.d/xray.conf"
block = """    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
        default_type text/plain;
    }
"""
with open(path) as f:
    text = f.read()
if "server {" in text:
    text = text.replace("server {", "server {\n" + block, 1)
    with open(path, "w") as f:
        f.write(text)
PYEOF
    nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
fi

# --force on every run risks Let's Encrypt duplicate-certificate
# rate limits when this is run often (cron, panel). Only force
# when asked (--force), when there is no cert yet, or when the
# cert expires within 30 days. A still-valid cert is left alone
# instead of being re-issued.
_issue_args=(--issue -d "$domain" --webroot /var/www/html --keylength ec-256)
if (( FORCE_RENEW == 1 )); then
    _issue_args+=(--force)
elif [[ ! -f /etc/xray/cert.crt || -f /etc/vpn/cert-selfsigned ]]; then
    _issue_args+=(--force)
else
    _exp=$(openssl x509 -in /etc/xray/cert.crt -noout -enddate 2>/dev/null | cut -d= -f2)
    _exp_epoch=$(date -d "$_exp" +%s 2>/dev/null || echo 0)
    _days_left=$(( (_exp_epoch - $(date +%s)) / 86400 ))
    if (( _days_left <= 30 )); then
        _issue_args+=(--force)
    else
        echo "Certificate for $domain is still valid for $_days_left days — skipping renewal (use --force to renew anyway)."
        exit 0
    fi
fi

~/.acme.sh/acme.sh "${_issue_args[@]}"; _rc=$?
# rc 2 = "not due yet" (cert already exists) — continue to install it.
(( _rc == 0 || _rc == 2 )) || { echo "Certificate issue failed (check DNS A record -> this server, DNS only / grey cloud, port 80 open)."; exit 1; }

~/.acme.sh/acme.sh --install-cert -d "$domain" --ecc \
    --key-file /etc/xray/private.key \
    --fullchain-file /etc/xray/cert.crt \
    --reloadcmd "systemctl reload nginx" || { echo "Certificate install failed."; exit 1; }

chmod 600 /etc/xray/private.key 2>/dev/null || true
chmod 644 /etc/xray/cert.crt 2>/dev/null || true
rm -f /etc/vpn/cert-selfsigned
cp -f /etc/xray/cert.crt /etc/ssl/certs/vpn.crt 2>/dev/null || true
cp -f /etc/xray/private.key /etc/ssl/private/vpn.key 2>/dev/null || true
chmod 600 /etc/ssl/private/vpn.key 2>/dev/null || true
systemctl reload nginx 2>/dev/null || true
# v2.52: stunnel4, Xray and sing-box all serve /etc/xray/cert.crt and
# keep the old certificate in memory until restarted — reloading
# nginx alone left them on the expired cert.
for _svc in stunnel4 xray sing-box; do
    if systemctl is-active --quiet "$_svc" 2>/dev/null; then
        systemctl restart "$_svc" 2>/dev/null || true
    fi
done
echo "Certificate renewed for $domain."
openssl x509 -in /etc/xray/cert.crt -noout -dates 2>/dev/null || true

# v2.48: when run interactively from the Tools menu, pause so the
# result is readable before returning to the menu. Non-TTY callers
# (panel, tools/domain.sh, cron) just exit normally.
if [[ -t 0 ]]; then
    echo ""
    if command -v pause >/dev/null 2>&1; then pause; else read -n 1 -s -r -p "Press any key to continue..."; echo ""; fi
    exec menu
fi
