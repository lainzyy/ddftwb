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

# v2.52: take the backup BEFORE writing the new config — the old
# order backed up AFTER the write, so on validation failure the
# "restore" copied the just-written broken config over itself and
# the next restart failed with an invalid config on disk.
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true

# v2.52 (M6): the userpass map used to be written raw
# ("    $u: $p"). A legacy/hand-edited password containing ':',
# '#', etc. broke the YAML and the live config with it. Build the
# map as quoted YAML (jq @json) so any password is safe; without
# jq, only alphanumeric passwords are written and the rest are
# skipped with a loud warning.
HY_USERPASS_LINES=""
HY_NUSERS=0
if command -v jq >/dev/null 2>&1; then
    HY_USERPASS_LINES=$(jq -Rnr '[inputs | select(test("^\\s*$") | not) | split(" ") | select(.[0] != null and .[0] != "" and .[1] != null and .[1] != "") | {name: .[0], password: .[1]}] | .[] | "    \(.name | @json): \(.password | @json)"' "$DB" 2>/dev/null)
    [[ -n "$HY_USERPASS_LINES" ]] && HY_NUSERS=$(printf '%s' "$HY_USERPASS_LINES" | grep -c '^    ')
else
    while read -r _u _p _exp; do
        [[ -z "$_u" ]] && continue
        if [[ "$_p" =~ ^[A-Za-z0-9]+$ ]]; then
            HY_USERPASS_LINES+="    $_u: $_p"$ '\n'
            HY_NUSERS=$((HY_NUSERS + 1))
        else
            echo "WARNING: skipping Hysteria2 user $_u — password contains characters that break the YAML config; re-add the user with a letters/digits password." >&2
        fi
    done < "$DB"
fi
# Warn if some .db lines did not make it into the config.
_db_lines=$(awk 'NF' "$DB" 2>/dev/null | wc -l)
if (( HY_NUSERS < _db_lines )); then
    echo "WARNING: $_db_lines line(s) in /etc/hysteria/users.db but only $HY_NUSERS user(s) written to the config — check for malformed lines (missing username/password)." >&2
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
    printf '%s' "$HY_USERPASS_LINES"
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
# Use the PATH-resolved binary (not a hardcoded path) for validation.
_HYSTERIA_BIN=$(command -v hysteria 2>/dev/null || true)
if [[ -n "$_HYSTERIA_BIN" ]]; then
    if ! "$_HYSTERIA_BIN" server -c "$CFG" --test 2>/dev/null; then
        echo "ERROR: new Hysteria2 config failed validation — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi
# A failed restart must not be swallowed: report it and exit non-zero.
if ! systemctl restart hysteria-server 2>/dev/null; then
    echo "ERROR: failed to restart hysteria-server." >&2
    exit 1
fi
if [[ "$(systemctl is-active hysteria-server 2>/dev/null)" != "active" ]]; then
    echo "ERROR: hysteria-server is not active after restart." >&2
    exit 1
fi
