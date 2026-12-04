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
USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {(.[1]): .[2]}] | add // {}' "$DB" 2>/dev/null || echo "{}")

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
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true
if command -v juicity-server >/dev/null 2>&1; then
    if ! jq empty "$CFG" >/dev/null 2>&1; then
        echo "ERROR: new Juicity config is not valid JSON — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi
systemctl restart juicity-server 2>/dev/null || true
