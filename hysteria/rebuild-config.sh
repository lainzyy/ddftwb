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

# Traffic Stats API secret (v2.49): the per-user counter source for
# usage collection (tools/usage-collect.sh). Generated ONCE and stored
# root-only (600); the collector reads it, it is never shown to users.
# The listener is loopback-only (127.0.0.1:10294) — no external
# exposure. If the secret file cannot be written, the trafficStats
# block is omitted below and Hysteria2 usage stays "not available"
# (the collector marks it so) instead of running unauthenticated.
HY_SECRET_FILE="/etc/hysteria/traffic-stats.secret"
HY_SECRET=""
if [[ -s "$HY_SECRET_FILE" ]]; then
    HY_SECRET=$(cat "$HY_SECRET_FILE" 2>/dev/null | tr -d '[:space:]')
else
    HY_SECRET=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
    printf '%s\n' "$HY_SECRET" > "$HY_SECRET_FILE" 2>/dev/null || HY_SECRET=""
    chmod 600 "$HY_SECRET_FILE" 2>/dev/null || true
fi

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
    # Traffic Stats API (v2.49): per-user tx/rx counters for
    # tools/usage-collect.sh (GET /traffic on 127.0.0.1:10294).
    # Regenerating this config restarts hysteria-server, which resets
    # the counters — the collector's delta logic handles that.
    if [[ -n "$HY_SECRET" ]]; then
        echo "trafficStats:"
        echo "  listen: 127.0.0.1:10294"
        echo "  secret: $HY_SECRET"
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
