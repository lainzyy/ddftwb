#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/nginx.sh
#  Installs Nginx as the reverse proxy (same method as the
#  AutoscriptXRAY base). Installs the main config and leaves
#  the Xray site to install/xray.sh.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "nginx" \
    /etc/nginx/nginx.conf \
    /etc/nginx/conf.d/default.conf \
    /etc/nginx/sites-enabled/default \
    /etc/nginx/sites-available/default || exit 1

BASE_DIR="$SCRIPT_DIR"

step "Installing Nginx Reverse Proxy..."
free_web_ports
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing nginx" apt install -y nginx curl wget || warn "Nginx install reported an error."

command -v nginx >/dev/null 2>&1 || {
    err "Nginx is not installed (apt install failed)."
    exit 1
}
rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default
mkdir -p /etc/nginx/conf.d /var/www/html /var/log/nginx || exit 1

if [[ ! -f "$BASE_DIR/config/nginx.conf" ]]; then
    err "nginx.conf not found in $BASE_DIR/config."
    exit 1
fi
cp "$BASE_DIR/config/nginx.conf" /etc/nginx/nginx.conf || exit 1
chmod 644 /etc/nginx/nginx.conf || exit 1
verify_copyright /etc/nginx/nginx.conf

# Minimal port-80 site serving ONLY the ACME HTTP-01 challenge.
# The main config has no server block at all, and the Xray site
# (written later, by install/xray.sh) cannot exist before the
# certificate — so without this site nothing listens on port 80
# and Let's Encrypt issuance times out, failing the whole Xray
# module. This file stays: the challenge location is harmless.
if [[ ! -s /etc/nginx/conf.d/xray.conf ]]; then
    cat >/etc/nginx/conf.d/default.conf <<'EOF' || exit 1
# 2026//ddftwb
# AutoVPN-Pro minimal port-80 site: serves only the ACME HTTP-01 challenge.
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
        default_type text/plain;
    }
    location / {
        return 404;
    }
}
EOF
    chmod 644 /etc/nginx/conf.d/default.conf || exit 1
    nginx_site_compat /etc/nginx/conf.d/default.conf || exit 1
else
    # The Xray site serves ACME in both direct and HAProxy modes.
    rm -f /etc/nginx/conf.d/default.conf || exit 1
fi

if ! nginx -t >/dev/null 2>&1; then
    err "Nginx config test failed."
    nginx -t || true
    exit 1
fi
enable_service nginx || exit 1
ok "Nginx installed. Main config: /etc/nginx/nginx.conf"
