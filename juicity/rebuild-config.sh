#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - juicity/rebuild-config.sh — rebuilds
# /etc/juicity/server.json from /etc/juicity/users.db
# (lines: "username uuid password expiry") and restarts the
# service. The TLS certificate is the Let's Encrypt cert at
# /etc/xray/cert.crt + /etc/xray/private.key (same cert as Xray).
# Users are a UUID -> password map; the UUID is the user
# identity. An empty users map is valid — the server starts
# and listens, but nobody can authenticate until a user is
# added.
set -u
DB="/etc/juicity/users.db"
CFG="/etc/juicity/server.json"
mkdir -p /etc/juicity
touch "$DB"

# Build the users object with jq (handles escaping).
# v3 (AVP-027): the old `|| echo "{}"` collapsed a jq parse
# failure into a valid EMPTY user map — a corrupt .db silently
# dropped every user. Fail closed instead: a parse failure aborts
# the rebuild and keeps the previous config.
if ! USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {(.[1]): .[2]}] | add // {}' "$DB" 2>/dev/null); then
    echo "ERROR: failed to parse /etc/juicity/users.db — keeping the previous config." >&2
    exit 1
fi

# v2.52 (M5): JSON validity alone is not enough — a malformed .db
# line (missing uuid or password) used to pass `jq empty` and go
# live as a broken user. Reject it before writing anything.
# v3 (AVP-027): also require every key to be a real UUID — a
# malformed line used to go live with a non-UUID key. (An empty
# users map is valid: `all(...)` on [] is true, and the server
# starts with nobody able to authenticate.)
if command -v jq >/dev/null 2>&1; then
    if ! printf '%s' "$USERS_JSON" | jq -e 'to_entries | all(.key != null and .key != "" and .key != "null" and .value != null and .value != "" and (.key | test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")))' >/dev/null 2>&1; then
        echo "ERROR: /etc/juicity/users.db has a malformed line (missing uuid/password, or uuid is not a valid UUID) — keeping the previous config." >&2
        exit 1
    fi
fi

# v2.52: take the backup BEFORE writing the new config — the old
# order backed up AFTER the write, so on validation failure the
# "restore" copied the just-written broken config over itself and
# the next restart failed with an invalid config on disk.
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true

jq -n --argjson users "$USERS_JSON" '{
  listen: ":8443",
  users: $users,
  certificate: "/etc/xray/cert.crt",
  private_key: "/etc/xray/private.key",
  congestion_control: "bbr",
  log_level: "info"
}' > "$CFG" 2>/dev/null || {
    echo "Failed to write $CFG (jq missing or bad input)." >&2
    exit 1
}
chmod 600 "$CFG"

# Validate + restart if the service exists. v2.48: a failed
# validation aborts (keeping the previous config) instead of
# restarting on a broken config anyway. (juicity-server has no
# config-test mode, so validation here is a JSON parse check.)
# v2.52: a JSON parse check is not enough — a user line with a
# missing uuid/password builds valid JSON with a null key/value
# (jq turns a null key into "null"), which the server rejects at
# runtime. Require every user to have a non-empty uuid AND a
# non-empty password. v3 (AVP-027): the uuid must also be a valid
# UUID, same as the pre-write check above.
if command -v juicity-server >/dev/null 2>&1; then
    if ! jq empty "$CFG" >/dev/null 2>&1 \
        || ! jq -e '.users | to_entries | all(.key != null and .key != "" and .value != null and .value != "" and (.key | test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")))' "$CFG" >/dev/null 2>&1; then
        echo "ERROR: new Juicity config is not valid (bad JSON, or a user with an empty/invalid uuid/password) — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi
# v2.52 (M5): a failed restart used to be swallowed (|| true),
# leaving the service down with exit 0. Fail loudly instead —
# but only when the service actually exists.
if systemctl cat juicity-server.service >/dev/null 2>&1; then
    if ! systemctl restart juicity-server; then
        echo "ERROR: juicity-server failed to restart." >&2
        exit 1
    fi
    if ! systemctl is-active --quiet juicity-server; then
        echo "ERROR: juicity-server is not active after restart." >&2
        exit 1
    fi
fi
