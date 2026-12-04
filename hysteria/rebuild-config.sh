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
    # Hysteria2 refuses to start with an empty userpass map
    # ("invalid config: auth.userpass: empty auth userpass"), so
    # when no real user exists yet, write a placeholder with a
    # random password nobody knows. It disappears the moment the
    # first real user is added (the config is rebuilt from
    # users.db, which has no placeholder in it).
    nusers=0
    while read -r u p _exp; do
        [[ -z "$u" ]] && continue
        echo "    $u: $p"
        nusers=$((nusers + 1))
    done < "$DB"
    if [[ "$nusers" -eq 0 ]]; then
        echo "    placeholder: $(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)"
    fi
    echo "masquerade:"
    echo "  type: proxy"
    echo "  proxy:"
    echo "    url: https://www.bing.com/"
    echo "    rewriteHost: true"
} > "$CFG"
chmod 600 "$CFG"

# Validate + restart if the service exists. v2.48: a failed
# validation aborts (keeping the previous config) instead of
# restarting on a broken config anyway.
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true
if command -v hysteria >/dev/null 2>&1; then
    if ! /usr/local/bin/hysteria server -c "$CFG" --test 2>/dev/null; then
        echo "ERROR: new Hysteria2 config failed validation — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi
systemctl restart hysteria-server 2>/dev/null || true
