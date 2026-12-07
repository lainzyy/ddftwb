#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro - hysteria1/rebuild-config.sh — rebuilds
# /etc/hysteria1/config.json from /etc/hysteria1/users.db
# (lines: "username password expiry") and restarts the service.
#
# Hysteria 1 (v1.3.5) facts — verified against the v1.3.5 source
# (app/cmd/config.go, app/auth/funcs.go) and by running the real
# binary locally, 2026-12-07:
# - The config is JSON, not YAML (a YAML file makes the binary
#   panic in its JSON5 parser). Always write JSON.
# - TLS is top-level "cert"/"key" strings, not a tls: object.
# - "obfs" is a plain STRING (the Salamander password). A
#   non-empty value enables Salamander obfuscation.
# - Auth mode "passwords" takes a LIST of passwords. There is NO
#   per-user userpass mode in v1: the server never sees
#   usernames, it only checks the client's password against the
#   list. So the config's password list is the union of every
#   user's password from users.db; the username lives only in
#   users.db (management) and in the link's #fragment.
# - An empty password list is VALID for v1 (the server starts
#   and rejects every login) — no placeholder user is needed.
# - v1 has NO --test flag, so validation is: JSON syntax check
#   with jq, then restart and check the UDP 2005 listener. If
#   the listener never appears, the previous config is restored
#   and the service is restarted on it (same guarantee as the
#   v2 rebuild's validate-before-restart, adapted to v1).
# The TLS certificate is the Let's Encrypt cert at
# /etc/xray/cert.crt + /etc/xray/private.key (same cert as Xray).
set -u
DB="/etc/hysteria1/users.db"
CFG="/etc/hysteria1/config.json"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/config-rebuild.sh" || exit 1
config_rebuild_begin "$CFG" hysteria1-server udp 2005 || exit 1
CFG="$_REBUILD_STAGE/config.json"
OBFS_FILE="/etc/hysteria1/obfs.secret"
mkdir -p /etc/hysteria1 || exit 1
touch "$DB" || exit 1

# Salamander obfuscation password — generated once by the
# installer, never regenerated here (regenerating would break
# every client at once). If the file is missing (older install),
# create it now so the config is never written without obfs.
OBFS=""
if [[ -s "$OBFS_FILE" ]]; then
    OBFS=$(cat "$OBFS_FILE" 2>/dev/null | tr -d '[:space:]')
fi
if [[ -z "$OBFS" ]]; then
    OBFS=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
    printf '%s\n' "$OBFS" > "$OBFS_FILE" 2>/dev/null || true
    chmod 600 "$OBFS_FILE" 2>/dev/null || true
fi

RECORDS=$(config_rebuild_records "$DB" 3) || exit 1
PASSES_JSON=$(printf '%s' "$RECORDS" | jq 'map(.[1])') || exit 1
jq -n --arg obfs "$OBFS" --argjson passes "$PASSES_JSON" \
    '{listen: ":2005", protocol: "udp", cert: "/etc/xray/cert.crt", key: "/etc/xray/private.key", up_mbps: 1000, down_mbps: 1000, alpn: "hysteria", obfs: $obfs, auth: {mode: "passwords", config: $passes}}' \
    > "$CFG" || exit 1

# The installer stages config before creating the unit; account operations
# apply it and recover the previous config if restart/listener checks fail.
config_rebuild_apply "$CFG" "$@" || exit 1
