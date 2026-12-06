#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/nginx.sh
#  Installs Nginx as the reverse proxy (same method as the
#  AutoscriptXRAY base). Installs the main config and leaves
#  the Xray site to install/xray.sh.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

BASE_DIR="$REPO_DIR"
[[ -d "$BASE_DIR" ]] || BASE_DIR="$SCRIPT_DIR"

step "Installing Nginx Reverse Proxy..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing nginx" apt install -y nginx curl wget || warn "Nginx install reported an error."

rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default
mkdir -p /etc/nginx/conf.d

if [[ ! -f "$BASE_DIR/config/nginx.conf" ]]; then
    err "nginx.conf not found in $BASE_DIR/config."
    exit 1
fi
cp "$BASE_DIR/config/nginx.conf" /etc/nginx/nginx.conf
chmod 644 /etc/nginx/nginx.conf
verify_copyright /etc/nginx/nginx.conf

# Minimal port-80 site serving ONLY the ACME HTTP-01 challenge.
# The main config has no server block at all, and the Xray site
# (written later, by install/xray.sh) cannot exist before the
# certificate — so without this site nothing listens on port 80
# and Let's Encrypt issuance times out, failing the whole Xray
# module. This file stays: the challenge location is harmless.
# v3 AVP-121: when HAProxy owns the public :80, this site must
# listen on the loopback port HAProxy forwards to (10080) — a
# reinstall that recreated a public :80 site made nginx fail to
# bind and took nginx/panel dark mid-install. Same detection as
# install/xray.sh (HAProxy enabled => loopback, else public).
if systemctl is-enabled haproxy 2>/dev/null | grep -q '^enabled'; then
    _CHALLENGE_HTTP="127.0.0.1:10080"
    _CHALLENGE_HTTP_V6="[::1]:10080"
else
    _CHALLENGE_HTTP="80"
    _CHALLENGE_HTTP_V6="[::]:80"
fi
cat > /etc/nginx/conf.d/default.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro minimal port-80 site: serves only the ACME HTTP-01 challenge.
server {
    listen $_CHALLENGE_HTTP default_server;
    listen $_CHALLENGE_HTTP_V6 default_server;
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
chmod 644 /etc/nginx/conf.d/default.conf

if ! nginx -t >/dev/null 2>&1; then
    err "Nginx config test failed."
    nginx -t || true
    exit 1
fi
enable_service nginx || exit 1
ok "Nginx installed. Main config: /etc/nginx/nginx.conf"
