#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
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
OBFS_FILE="/etc/hysteria1/obfs.secret"
mkdir -p /etc/hysteria1
touch "$DB"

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

# v2.52: take the backup BEFORE writing the new config — the old
# order backed up AFTER the write, so on validation failure the
# "restore" copied the just-written broken config over itself and
# the next restart failed with an invalid config on disk.
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true

# Build the password list from users.db (field 2 of every
# non-empty line). Passwords are alphanumeric-only by
# valid_password() at add time, so they are JSON-safe in every
# path below. Warn if some .db lines did not make it into the
# list (malformed lines — missing password).
PASSES_JSON="[]"
NUSERS=0
if command -v jq >/dev/null 2>&1; then
    PASSES_JSON=$(jq -Rnr '[inputs | select(test("^\\s*$") | not) | split(" ") | select(length > 1 and .[1] != "") | .[1]]' "$DB" 2>/dev/null || echo '[]')
    NUSERS=$(printf '%s' "$PASSES_JSON" | jq 'length' 2>/dev/null || echo 0)
else
    _lines=""
    while read -r _u _p _exp; do
        [[ -z "$_u" ]] && continue
        if [[ "$_p" =~ ^[A-Za-z0-9]+$ ]]; then
            _lines+="\"$_p\","
            NUSERS=$((NUSERS + 1))
        else
            echo "WARNING: skipping Hysteria1 user $_u — password contains characters that break the JSON config; re-add the user with a letters/digits password." >&2
        fi
    done < "$DB"
    PASSES_JSON="[${_lines%,}]"
fi
_db_lines=$(awk 'NF' "$DB" 2>/dev/null | wc -l)
if (( NUSERS < _db_lines )); then
    echo "WARNING: $_db_lines line(s) in /etc/hysteria1/users.db but only $NUSERS password(s) written to the config — check for malformed lines (missing username/password)." >&2
fi

# Write the config as JSON (v1 reads JSON only). The whole file
# is built with jq when available, so any password is escaped
# correctly; the no-jq fallback above only ever emits
# alphanumeric passwords.
if command -v jq >/dev/null 2>&1; then
    if ! jq -n --arg obfs "$OBFS" --argjson passes "$PASSES_JSON" \
        '{listen: ":2005", protocol: "udp", cert: "/etc/xray/cert.crt", key: "/etc/xray/private.key", up_mbps: 1000, down_mbps: 1000, alpn: "hysteria", obfs: $obfs, auth: {mode: "passwords", config: $passes}}' \
        > "$CFG.tmp" 2>/dev/null; then
        echo "ERROR: failed to build the Hysteria1 config — keeping the previous config." >&2
        rm -f "$CFG.tmp"
        exit 1
    fi
    mv -f "$CFG.tmp" "$CFG"
else
    {
        echo "{"
        echo "  \"listen\": \":2005\","
        echo "  \"protocol\": \"udp\","
        echo "  \"cert\": \"/etc/xray/cert.crt\","
        echo "  \"key\": \"/etc/xray/private.key\","
        echo "  \"up_mbps\": 1000,"
        echo "  \"down_mbps\": 1000,"
        echo "  \"alpn\": \"hysteria\","
        echo "  \"obfs\": \"$OBFS\","
        echo "  \"auth\": { \"mode\": \"passwords\", \"config\": $PASSES_JSON }"
        echo "}"
    } > "$CFG"
fi
chmod 600 "$CFG"

# JSON syntax check (v1 has no --test flag — a malformed file
# would kill the service on restart, so catch it here).
if command -v jq >/dev/null 2>&1; then
    if ! jq -e . "$CFG" >/dev/null 2>&1; then
        echo "ERROR: new Hysteria1 config is not valid JSON — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi

# Restart and verify the listener. If it never appears, restore
# the previous config and restart on it instead of leaving a
# broken config live (v1 has no --test flag, so this restart +
# listener check IS the validation).
if ! systemctl restart hysteria1-server 2>/dev/null; then
    echo "ERROR: failed to restart hysteria1-server." >&2
    exit 1
fi
_HY1_OK=0
for _i in $(seq 1 10); do
    if ss -uln 2>/dev/null | grep -q ':2005 '; then _HY1_OK=1; break; fi
    sleep 1
done
if (( _HY1_OK == 0 )); then
    echo "ERROR: hysteria1-server is not listening on UDP 2005 after restart — restoring the previous config." >&2
    [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
    systemctl restart hysteria1-server 2>/dev/null || true
    exit 1
fi
if [[ "$(systemctl is-active hysteria1-server 2>/dev/null)" != "active" ]]; then
    echo "ERROR: hysteria1-server is not active after restart." >&2
    exit 1
fi
