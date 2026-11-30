#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/webui.sh
#  Installs the Web UI (Flask) behind Nginx at /panel/.
#  Asks for the admin username/password (never writes a
#  default password). The password is stored as a werkzeug
#  hash in /etc/vpn/webui.conf (600). The service binds
#  127.0.0.1 on an internal port; Nginx proxies /panel/ to it.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing the Web UI..."
apt update -y >/dev/null 2>&1 || warn "apt update failed; continuing."
apt install -y python3-pip python3-flask >/dev/null 2>&1 || warn "Flask package install reported an error."
python3 -m pip install --break-system-packages "Flask>=3.0" >/dev/null 2>&1 \
    || python3 -c "import flask" 2>/dev/null \
    || warn "Flask is not available — the Web UI cannot start without it."
python3 -c "import flask" 2>/dev/null || { err "Flask is not installed. Install it and re-run this script."; exit 1; }

mkdir -p /etc/autoscriptvpn/webui /etc/vpn
cp -rf "$SCRIPT_DIR/webui/"* /etc/autoscriptvpn/webui/ 2>/dev/null || true
chmod 755 /etc/autoscriptvpn/webui/app.py /etc/autoscriptvpn/webui/telegram_bot.py 2>/dev/null || true

# ---------- admin credentials (asked, never defaulted) ----------
if [[ ! -f /etc/vpn/webui.conf ]]; then
    WEBUI_USER="admin"
    read -rp "Web UI admin username [admin]: " _u || true
    [[ -n "$_u" ]] && WEBUI_USER="$_u"
    WEBUI_PASS=""
    while [[ -z "$WEBUI_PASS" ]]; do
        read -rsp "Web UI admin password: " WEBUI_PASS || true
        echo "" >&2
        [[ -z "$WEBUI_PASS" ]] && err "Password must not be empty."
    done
    WEBUI_HASH=$(python3 -c "
from werkzeug.security import generate_password_hash
import sys
print(generate_password_hash(sys.argv[1]))" "$WEBUI_PASS" 2>/dev/null)
    [[ -n "$WEBUI_HASH" ]] || { err "Could not hash the password."; exit 1; }
    cat > /etc/vpn/webui.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
WEBUI_USER=$WEBUI_USER
WEBUI_PASS_HASH=$WEBUI_HASH
WEBUI_PORT=18080
WEBUI_BIND=127.0.0.1
EOF
    chmod 600 /etc/vpn/webui.conf
    step "Web UI admin user: $WEBUI_USER (change the password after first login: Tools > Change Web UI password)"
fi

# ---------- secret key ----------
if [[ ! -f /etc/vpn/webui-secret ]]; then
    python3 -c "import secrets; print(secrets.token_hex(32))" > /etc/vpn/webui-secret 2>/dev/null || true
    chmod 600 /etc/vpn/webui-secret
fi

# ---------- service ----------
cp "$SCRIPT_DIR/webui/autovpn-webui.service" /etc/systemd/system/autovpn-webui.service
chmod 644 /etc/systemd/system/autovpn-webui.service

# ---------- Nginx /panel/ location (added to both server blocks) ----------
if [[ -f /etc/nginx/conf.d/xray.conf ]]; then
    if ! grep -q "location /panel/" /etc/nginx/conf.d/xray.conf; then
        python3 - "$SCRIPT_DIR" <<'PYEOF'
import sys, re
path = "/etc/nginx/conf.d/xray.conf"
snippet = """    # AutoVPN-Pro Web UI
    location /panel/ {
        proxy_pass http://127.0.0.1:18080/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
"""
with open(path) as f:
    text = f.read()
# insert before the closing brace of each server block
parts = text.split("server {")
out = [parts[0]]
for block in parts[1:]:
    idx = block.rfind("}")
    out.append("server {" + block[:idx] + snippet + block[idx:])
with open(path, "w") as f:
    f.write("".join(out))
print("Web UI location added to the Nginx site.")
PYEOF
        nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null \
            || warn "Nginx reload failed after adding /panel/."
    fi
fi

enable_service autovpn-webui
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
ok "Web UI installed. Open https://$domain/panel/ and log in."
