#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - hysteria/rebuild-config.sh — rebuilds
# /etc/hysteria/config.yaml from /etc/hysteria/users.db
# (lines: "username password expiry") and restarts the service.
# The TLS certificate is the Let's Encrypt cert at
# /etc/xray/cert.crt + /etc/xray/private.key (same cert as Xray).
set -u
DB="/etc/hysteria/users.db"
CFG="/etc/hysteria/config.yaml"
mkdir -p /etc/hysteria
touch "$DB"

{
    echo "# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved."
    echo "# AutoVPN-Pro - Hysteria2 server config (generated — do not edit by hand)."
    echo "listen: :443"
    echo "tls:"
    echo "  cert: /etc/xray/cert.crt"
    echo "  key: /etc/xray/private.key"
    echo "auth:"
    echo "  type: userpass"
    echo "  userpass:"
    while read -r u p _exp; do
        [[ -z "$u" ]] && continue
        echo "    $u: $p"
    done < "$DB"
    echo "masquerade:"
    echo "  type: proxy"
    echo "  proxy:"
    echo "    url: https://www.bing.com/"
    echo "    rewriteHost: true"
} > "$CFG"
chmod 600 "$CFG"

# Validate + restart if the service exists.
if command -v hysteria >/dev/null 2>&1; then
    /usr/local/bin/hysteria server -c "$CFG" --test 2>/dev/null || true
fi
systemctl restart hysteria-server 2>/dev/null || true
