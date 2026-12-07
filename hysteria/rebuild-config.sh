#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro - hysteria/rebuild-config.sh — rebuilds
# /etc/hysteria/config.yaml from /etc/hysteria/users.db
# (lines: "username password expiry") and restarts the service.
# The TLS certificate is the Let's Encrypt cert at
# /etc/xray/cert.crt + /etc/xray/private.key (same cert as Xray).
set -u
DB="/etc/hysteria/users.db"
CFG="/etc/hysteria/config.yaml"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/config-rebuild.sh" || exit 1
config_rebuild_begin "$CFG" hysteria-server udp 443 || exit 1
CFG="$_REBUILD_STAGE/config.yaml"
mkdir -p /etc/hysteria || exit 1
touch "$DB" || exit 1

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

RECORDS=$(config_rebuild_records "$DB" 3) || exit 1
HY_NUSERS=$(printf '%s' "$RECORDS" | jq length) || exit 1
HY_USERPASS_LINES=$(printf '%s' "$RECORDS" | jq -r '.[] | "    \(.[0] | @json): \(.[1] | @json)"') || exit 1

{
    echo "# 2026//ddftwb"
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
    printf '%s\n' "$HY_USERPASS_LINES"
    if [[ "$HY_NUSERS" -eq 0 ]]; then
        echo "    placeholder: $(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)"
    fi
    # Traffic Stats API (v2.49): per-user tx/rx counters for
    # tools/usage-collect.sh (GET /traffic on 127.0.0.1:10294).
    # Regenerating this config restarts hysteria-server, which resets
    # the counters — the collector's delta logic handles that.
    if [[ -n "$HY_SECRET" ]]; then
        echo "trafficStats:"
        echo "  listen: 127.0.0.1:10294"
        printf '  secret: %s\n' "$(printf '%s' "$HY_SECRET" | jq -Rs .)"
    fi
    echo "masquerade:"
    echo "  type: proxy"
    echo "  proxy:"
    echo "    url: https://www.bing.com/"
    echo "    rewriteHost: true"
} > "$CFG" || exit 1
chmod 600 "$CFG"

# The installer stages config before creating the unit; account operations
# apply it and recover the previous config if restart/listener checks fail.
config_rebuild_apply "$CFG" "$@" || exit 1
